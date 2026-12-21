import Foundation
import KeyboardTriggers
import KeyCodeSystem

/// One isolated attempt at a reserved three-key leaf. Never installs a rule or dispatches an action.
final class SecondPartialGate {
  struct Review: Equatable {
    let workflowID: String
    let bundle: String
    let layout: Data
    // Renew on focus, configuration, mode or permission changes, including away and back.
    let generation: UUID
    let runnableOwners: Set<String>
  }

  private let review: Review
  private let path: [KeyboardTriggers.Signature]
  private let delay: Duration
  private var session: KeyboardTriggers.SequenceSession
  private var second: Duration?
  private var finished = false

  init?(
    _ workflow: ConfigurationDocument.Workflow,
    rules: [KeyboardTriggers.Rule],
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    review: Review,
  ) {
    guard workflow.isEnabled, review.workflowID == workflow.id, review.layout == layout.fingerprint,
          let trigger = workflow.trigger, let milliseconds = workflow.legacyLeaderDelay,
          milliseconds > 0 else { return nil }

    let data = Data(trigger.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any], envelope.count == 1,
          let fields = envelope["keyboardShortcuts"] as? [String: Any],
          Set(fields.keys) == ["allowRepeat", "holdDuration", "shortcuts"],
          let repeatFlag = fields["allowRepeat"] as? NSNumber, CFGetTypeID(repeatFlag) == CFBooleanGetTypeID(),
          !repeatFlag.boolValue,
          let raw = fields["shortcuts"] as? [[String: Any]], raw.count == 3,
          raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) }),
          let keys = try? JSONDecoder().decode(
            [KeyboardTriggers.SavedShortcut].self,
            from: JSONSerialization.data(withJSONObject: raw),
          ),
          let path = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode).signatures(for: keys) else { return nil }

    // Only the isolated copy can complete the leaf. It cannot acquire either partial.
    var family = rules.filter { $0.signature == path[0] }
    let indices = family.indices.filter { family[$0].workflowID == workflow.id }
    guard indices.count == 1, let index = indices.first else { return nil }

    let leaf = family[index]
    guard !leaf.isAvailable, leaf.isGroupEnabled, leaf.isWorkflowEnabled, !leaf.passthrough,
          !leaf.endsWithAnyKey, !leaf.leaderKey, leaf.modeIDs.isEmpty, leaf.allowedBundleIdentifiers == [review.bundle],
          leaf.disallowedBundleIdentifiers.isEmpty, leaf.continuation == Array(path.dropFirst()) else { return nil }

    family[index] = .init(
      workflowID: workflow.id,
      signature: leaf.signature,
      allowedBundleIdentifiers: [review.bundle],
      continuation: leaf.continuation,
      allowRepeat: false,
      holdDuration: leaf.holdDuration,
      requiresOwnedPrefix: true,
    )
    self.review = review
    self.path = path
    delay = .milliseconds(milliseconds)
    session = .init(matcher: .init(rules: family), timeout: .seconds(1), replayEarlyRollover: true)
  }

  func cancel() { finished = true }

  func release(_ keyCode: UInt16) {
    if keyCode == path[0].keyCode { cancel() }
  }

  func receive(
    _ key: KeyboardTriggers.Signature,
    at time: Duration,
    review current: Review?,
    repeating: Bool = false,
  ) -> KeyboardTriggers.SequenceMatch {
    let index = session.pendingChordCount
    guard !finished, !Task.isCancelled, current == review, !repeating, time >= .zero,
          index < path.count, key == path[index]
    else {
      cancel()
      return .unavailable
    }

    let elapsed = second.map { time - $0 }
    let ready = index == 2 && elapsed.map { $0 >= delay && $0 < .seconds(1) } == true
    let decision = session.receiveDecision(key, at: time, frontmostBundleIdentifier: review.bundle) { [review] id in
      id == review.workflowID ? ready : review.runnableOwners.contains(id)
    }
    guard decision.disposition == .suppress, decision.replayTaps.isEmpty else {
      cancel()
      return .unavailable
    }

    let advanced = session.pendingChordCount == index + 1 && session.heldPrefixSignature == path[0]
    if index < 2, decision.match == .partial, advanced {
      if index == 1 { second = time }
      return .partial
    }
    cancel()
    guard ready, decision.match == .exact(review.workflowID) else { return .unavailable }

    return .exact(review.workflowID)
  }
}
