import Carbon

public extension KeyboardTriggers {
  struct SequenceSession: Sendable {
    private let matcher: Matcher
    let timeout: Duration
    private let useLegacyFunctionKeyFallback: Bool
    let useLegacyRapidLeaderTap: Bool
    private let replayEarlyRollover: Bool
    private let keepPressedLeaderUntilRelease: Bool
    var lastKeyRelease: Duration?
    private var prefix: [Signature] = []
    private var ownsPrefix = false
    private var retainedModifiers: UInt64 = 0
    private var retainedAfterCompletion = false
    public private(set) var retainsAcrossFocus = false
    var lastInput: Duration?
    var app: String?
    var modes: [String] = []
    var suppressedKeyCodes: Set<UInt16> = []
    var repeating: RepeatBinding?
    var pendingHold: PendingHold?
    var pendingRelease: PendingRelease?
    var heldPrefix: HeldPrefix?
    var leader: LeaderPrefix?
    static let leaderGrace = Duration.milliseconds(100)
    private static let rapidLeaderWindow = Duration.milliseconds(300)

    /// The pending prefix length after a partial match, including this key.
    public var pendingChordCount: Int { prefix.count }

    /// Check a competing two-stroke path without changing the active sequence.
    public func reservesContinuation(
      _ prefix: Signature, followedBy key: Signature, bundle: String,
      canRunWorkflow: @escaping (String) -> Bool,
    ) -> Bool {
      var probe = self
      probe.reset()
      let first = probe.receiveDecision(
        prefix,
        at: .zero,
        frontmostBundleIdentifier: bundle,
        canRunWorkflow: canRunWorkflow,
      )
      guard first.match == .partial, first.disposition == .suppress else { return false }

      return probe.receiveDecision(key, at: .zero, frontmostBundleIdentifier: bundle, canRunWorkflow: canRunWorkflow)
        .disposition == .suppress
    }

    public var pressedLeader: Signature? {
      guard let leader, leader.releasedAt == nil else { return nil }

      return leader.signature
    }

    struct RepeatBinding: Sendable {
      let signature: Signature
      let workflowID: String
      let app: String?
      let modes: [String]
    }

    struct PendingHold: Sendable {
      let keyCode: UInt16
      let workflowID: String
      let startedAt: Duration
      let deadline: Duration
      let app: String?
      let modes: [String]
    }

    struct PendingRelease: Sendable {
      let keyCode: UInt16
      let workflowID: String
      let startedAt: Duration
      let minimumHold: Duration
    }

    struct HeldPrefix: Sendable {
      let signature: Signature
      let readyAt: Duration
      var retainedLeaves = 0
    }

    public var heldPrefixSignature: Signature? { heldPrefix?.signature }

    struct LeaderPrefix: Sendable {
      let signature: Signature
      let startedAt: Duration
      var releasedAt: Duration?
      var used = false
    }

    /// The timeout is measured between consecutive keys using caller-supplied monotonic time.
    /// Opt into rapid leader taps by supplying physical key-ups via `releaseDecision`.
    public init(
      matcher: Matcher, timeout: Duration, useLegacyFunctionKeyFallback: Bool = false,
      useLegacyRapidLeaderTap: Bool = false, keepPressedLeaderUntilRelease: Bool = false,
      replayEarlyRollover: Bool = false,
    ) {
      self.matcher = matcher
      self.timeout = timeout
      self.useLegacyFunctionKeyFallback = useLegacyFunctionKeyFallback
      self.useLegacyRapidLeaderTap = useLegacyRapidLeaderTap
      self.replayEarlyRollover = replayEarlyRollover
      self.keepPressedLeaderUntilRelease = keepPressedLeaderUntilRelease
    }

    /// Feed eligible non-repeating key-down events only. A mismatch retries the current key as
    /// a fresh start. At a shared prefix, scope/mode and rule order choose
    /// between completing a shortcut and waiting for another key.
    /// Use `receiveDecision` for event dispositions, holds, and replay.
    public mutating func receive(
      _ signature: Signature, at time: Duration, frontmostBundleIdentifier: String?, enabledModeIDs: [String] = [],
    ) -> SequenceMatch {
      receiveDecision(
        signature,
        at: time,
        frontmostBundleIdentifier: frontmostBundleIdentifier,
        enabledModeIDs: enabledModeIDs,
      ).match
    }

    /// Reports how the host should handle a non-repeating key-down alongside the match.
    /// It does not post events, run workflows, or change previously handled keys.
    /// Service due leader replays before routing this key-down.
    public mutating func receiveDecision(
      _ signature: Signature,
      at time: Duration, frontmostBundleIdentifier: String?,
      enabledModeIDs: [String] = [],
      canRunWorkflow: ((String) -> Bool)? = nil,
    ) -> Decision {
      modifiersChanged(flags: signature.flags)
      repeating = nil
      pendingHold = nil
      pendingRelease = nil
      if let lastInput {
        let sameScope = app == frontmostBundleIdentifier && modes == enabledModeIDs
        if sameScope, let replay = earlyRollover(signature, at: time, after: lastInput) { return replay }
        if prefixExpired(at: time, after: lastInput) || (!retainsAcrossFocus && !sameScope) { clearPrefix() }
      }

      prefix.append(signature)
      var result = resolve(
        signature,
        app: frontmostBundleIdentifier,
        modes: enabledModeIDs,
        canRunWorkflow: canRunWorkflow,
      )
      if keepPressedLeaderUntilRelease, let leader, let rule = result.rule, rule.leaderKey,
         let minimum = rule.holdDuration,
         time - leader.startedAt < minimum { result = (.noMatch, nil) }
      if result.decision.match == .noMatch, prefix.count > 1 {
        clearPrefix()
        prefix = [signature]
        result = resolve(
          signature,
          app: frontmostBundleIdentifier,
          modes: enabledModeIDs,
          canRunWorkflow: canRunWorkflow,
        )
      }

      let decision = advancePrefix(result, signature, at: time, app: frontmostBundleIdentifier, modes: enabledModeIDs)
      return trackKey(
        decision,
        rule: result.rule,
        signature,
        at: time,
        scope: (frontmostBundleIdentifier, enabledModeIDs),
      )
    }

    private mutating func resolve(
      _ signature: Signature,
      app: String?,
      modes: [String], canRunWorkflow: ((String) -> Bool)?,
    ) -> (decision: Decision, rule: Rule?) {
      let exact = matcher.matchSequence(
        prefix,
        frontmostBundleIdentifier: app,
        enabledModeIDs: modes,
        ownsPrefix: ownsPrefix,
        canRunWorkflow: canRunWorkflow,
      )
      guard exact.decision.match == .noMatch, useLegacyFunctionKeyFallback else { return exact }

      let index = prefix.count - 1
      for candidate in signature.functionKeyFallbacks {
        prefix[index] = candidate
        let result = matcher.matchSequence(
          prefix,
          frontmostBundleIdentifier: app,
          enabledModeIDs: modes,
          ownsPrefix: ownsPrefix,
          canRunWorkflow: canRunWorkflow,
        )
        if result.decision.match != .noMatch { return result }
      }
      prefix[index] = signature
      return exact
    }

    /// Call on each observed app or mode transition, even if a later transition
    /// restores the original context. Cancel pending matches without discarding
    /// physical key-up suppression or an armed release follow-up.
    public mutating func invalidateMatchingContext() {
      if !retainsAcrossFocus { clearPrefix() }
      pendingHold = nil
      repeating = nil
    }

    public mutating func modifiersChanged(flags: UInt64, at time: Duration? = nil) {
      // v3 interrupts a waiting tap, not an already held modifier-changing sequence.
      if let time, let heldPrefix, flags != heldPrefix.signature.flags, time < heldPrefix.readyAt { clearPrefix() }
      // v3's first held match bypasses keepLastPartialMatch; later retained matches clear on modifier release.
      if let heldPrefix, heldPrefix.retainedLeaves > 1,
         flags & heldPrefix.signature.workflowSignature.flags == 0 { clearPrefix() }
      guard retainedModifiers != 0 else { return }

      retainedModifiers &= flags
      if retainedModifiers == 0 {
        if retainedAfterCompletion {
          clearPrefix()
        } else { retainsAcrossFocus = false }
      }
    }

    /// Clear the sequence and key pairings when the host loses the input stream,
    /// such as on tap disruption or capture handoff.
    public mutating func reset() {
      clearPrefix()
      invalidateMatchingContext()
      lastKeyRelease = nil
      suppressedKeyCodes.removeAll(keepingCapacity: true)
      pendingRelease = nil
    }

    mutating func clearPrefix() {
      ownsPrefix = false
      retainedModifiers = 0
      retainedAfterCompletion = false
      retainsAcrossFocus = false
      prefix.removeAll(keepingCapacity: true)
      lastInput = nil
      app = nil
      modes = []
      heldPrefix = nil
      leader = nil
    }

    private func leaderExpired(at time: Duration) -> Bool {
      guard let releasedAt = leader?.releasedAt else { return false }

      return time < releasedAt || time - releasedAt >= Self.leaderGrace
    }
  }
}

private extension KeyboardTriggers.SequenceSession {
  mutating func earlyRollover(
    _ signature: KeyboardTriggers.Signature, at time: Duration, after last: Duration,
  ) -> KeyboardTriggers.Decision? {
    guard replayEarlyRollover, let heldPrefix, time >= last, time < heldPrefix.readyAt,
          signature != heldPrefix.signature, signature.flags == heldPrefix.signature.flags else { return nil }

    clearPrefix()
    suppressedKeyCodes.insert(signature.keyCode)
    return KeyboardTriggers.Decision(
      match: .noMatch,
      disposition: .suppress,
      replayTaps: [heldPrefix.signature, signature],
    )
  }

  func prefixExpired(at time: Duration, after last: Duration) -> Bool {
    // The hold itself does not use up the time budget for the next key.
    let start = max(last, heldPrefix?.readyAt ?? last)
    let held = retainedModifiers != 0 || (keepPressedLeaderUntilRelease && pressedLeader != nil)
    return time < start || (time - start >= timeout && !held) || leaderExpired(at: time)
  }

  mutating func advancePrefix(
    _ result: (decision: KeyboardTriggers.Decision, rule: KeyboardTriggers.Rule?),
    _ signature: KeyboardTriggers.Signature, at time: Duration,
    app frontmostBundleIdentifier: String?, modes enabledModeIDs: [String],
  ) -> KeyboardTriggers.Decision {
    var decision = result.decision
    if prefix.count > 1, decision.match != .noMatch { leader?.used = true }
    if decision.match == .partial {
      ownsPrefix = decision.disposition == .suppress && (prefix.count == 1 || ownsPrefix)
      if let rule = result.rule, !rule.passthrough, leader == nil {
        if prefix.count == 1, rule.retainWhileModifierHeld, !rule.leaderKey, rule.holdDuration == nil {
          retainedModifiers = signature.workflowSignature.flags
          retainsAcrossFocus = retainedModifiers != 0 && (rule.allowedBundleIdentifiers.isEmpty ||
            (rule.allowedBundleIdentifiers.contains("*") && !rule.allowedBundleIdentifiers
              .contains(frontmostBundleIdentifier ?? "")))
        }
        if let duration = rule.holdDuration, duration > .zero, !keepPressedLeaderUntilRelease || !rule.leaderKey {
          // v3 replaces the held key on a second timed partial, replaying the previous tap once.
          if let previous = heldPrefix, previous.signature != signature {
            decision = KeyboardTriggers.Decision(
              match: .partial,
              disposition: .suppress,
              replayTaps: [previous.signature],
              consumesPrefix: decision.consumesPrefix,
            )
          }
          heldPrefix = .init(signature: signature, readyAt: time + duration)
        } else if prefix.count == 1, rule.leaderKey {
          if isRapidTap(at: time) {
            clearPrefix()
            suppressedKeyCodes.insert(signature.keyCode)
            return KeyboardTriggers.Decision(match: .noMatch, disposition: .suppress, replayTaps: [signature])
          }
          leader = .init(signature: signature, startedAt: time)
        }
      }
      lastInput = time
      app = frontmostBundleIdentifier
      modes = enabledModeIDs
    } else if result.rule?.keepLastPartialMatch == true, heldPrefix != nil {
      heldPrefix?.retainedLeaves += 1
      prefix.removeLast()
      lastInput = time
    } else if case .exact = decision.match, retainedModifiers != 0 || pressedLeader != nil {
      retainedAfterCompletion = retainedModifiers != 0
      prefix.removeLast(prefix.count - 1)
      lastInput = time
    } else {
      clearPrefix()
    }
    return decision
  }

  func isRapidTap(at time: Duration) -> Bool {
    guard useLegacyRapidLeaderTap, let lastKeyRelease, time >= lastKeyRelease else { return false }

    return time - lastKeyRelease < Self.rapidLeaderWindow
  }

  mutating func trackKey(
    _ decision: KeyboardTriggers.Decision, rule: KeyboardTriggers.Rule?, _ signature: KeyboardTriggers.Signature,
    at time: Duration, scope: (app: String?, modes: [String]),
  ) -> KeyboardTriggers.Decision {
    if decision.disposition == .suppress {
      suppressedKeyCodes.insert(signature.keyCode)
    } else {
      suppressedKeyCodes.remove(signature.keyCode)
    }
    guard let rule, case let .exact(workflowID) = decision.match else { return decision }

    if rule.isSingleKey, let duration = rule.holdDuration, duration > .zero {
      let deadline = time + duration
      pendingHold = .init(
        keyCode: signature.keyCode,
        workflowID: workflowID,
        startedAt: time,
        deadline: deadline,
        app: scope.app,
        modes: scope.modes,
      )
      return KeyboardTriggers.Decision(match: .noMatch, disposition: decision.disposition, holdDeadline: deadline)
    }
    if let minimumHold = rule.releaseAfter, minimumHold >= .zero {
      pendingRelease = .init(
        keyCode: signature.keyCode,
        workflowID: workflowID,
        startedAt: time,
        minimumHold: minimumHold,
      )
    } else if rule.allowRepeat {
      repeating = .init(
        signature: signature,
        workflowID: workflowID,
        app: scope.app,
        modes: scope.modes,
      )
    }
    return decision
  }
}
