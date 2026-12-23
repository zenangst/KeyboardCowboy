@testable import Configuration
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Testing

@MainActor
struct SecondPartialGateTests {
  private let layout: KeyCodeSystem.Layout.ShortcutLookup
  private let path: [KeyboardTriggers.Signature]
  private let rules: [KeyboardTriggers.Rule]
  private let review: SecondPartialGate.Review
  private let workflow: ConfigurationDocument.Workflow

  init() throws {
    let lookup = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    layout = lookup
    let compiler = KeyboardTriggers.Compiler(lookup: lookup.triggerKeyCode)
    let keys = try #require(compiler.signatures(for: [.init(key: "a"), .init(key: "b"), .init(key: "c")]))
    path = keys
    review = .init(
      workflowID: "leaf",
      bundle: "example.editor",
      layout: lookup.fingerprint,
      generation: UUID(),
      runnableOwners: ["owner"],
    )
    rules = [
      .init(
        workflowID: "leaf",
        signature: keys[0],
        allowedBundleIdentifiers: ["example.editor"],
        continuation: Array(keys.dropFirst()),
        allowRepeat: false,
        isAvailable: false,
      ),
      .init(
        workflowID: "owner",
        signature: keys[0],
        allowedBundleIdentifiers: ["example.editor"],
        continuation: [keys[2]],
        holdDuration: .milliseconds(57),
      ),
    ]
    let trigger =
      LegacyJSON(
        #"""
        {"keyboardShortcuts":{"allowRepeat":false,"holdDuration":0.05,"shortcuts":[{"key":"a"},{"key":"b"},\#
        {"key":"c"}]}}
        """#,
      )
    workflow = .init(id: "leaf", name: "", isEnabled: true, commands: [], trigger: trigger)
  }

  @Test(arguments: [57, 93, 250], [-1, 0, 56, 57, 58, 999, 1000])
  func `deadline starts at actual second partial and consumes every attempt`(_ start: Int, _ elapsed: Int) throws {
    let gate = try #require(SecondPartialGate(workflow, rules: rules, layout: layout, review: review))
    #expect(gate.receive(path[0], at: .zero, review: review) == .partial)
    #expect(gate.receive(path[1], at: .milliseconds(start), review: review) == .partial)
    let result = gate.receive(path[2], at: .milliseconds(start + elapsed), review: review)
    #expect(result == ((57 ..< 1000).contains(elapsed) ? .exact("leaf") : .unavailable))
    #expect(gate.receive(path[2], at: .milliseconds(start + 1100), review: review) == .unavailable)
  }

  @Test(arguments: ["release", "cancel", "revoked", "generation", "repeat", "wrong", "earlyRoot", "timeout", "shadow"])
  func `stale or unauthorized continuations cannot complete`(_ change: String) throws {
    var family = rules
    if change == "shadow" {
      family.insert(.init(
        workflowID: "other",
        signature: path[0],
        allowedBundleIdentifiers: [review.bundle],
        continuation: Array(path.dropFirst()),
      ), at: 1)
    }
    let gate = try #require(SecondPartialGate(workflow, rules: family, layout: layout, review: review))
    #expect(gate.receive(path[0], at: .zero, review: review) == .partial)
    let start = change == "earlyRoot" ? 56 : change == "timeout" ? 1057 : 100
    let partial = gate.receive(path[1], at: .milliseconds(start), review: review)
    #expect(partial == (start == 100 ? .partial : .unavailable))
    if change == "release" { gate.release(path[0].keyCode) }
    if change == "cancel" { gate.cancel() }
    let replacement = SecondPartialGate.Review(
      workflowID: "leaf",
      bundle: review.bundle,
      layout: review.layout,
      generation: UUID(),
      runnableOwners: review.runnableOwners,
    )
    let current = change == "revoked" ? nil : change == "generation" ? replacement : review
    #expect(gate.receive(
      path[change == "wrong" ? 1 : 2],
      at: .milliseconds(start + 57),
      review: current,
      repeating: change == "repeat",
    ) == .unavailable)
    #expect(gate.receive(path[2], at: .milliseconds(start + 58), review: review) == .unavailable)
  }

  @Test func `a reservation alone never owns the root or changes its siblings`() throws {
    let denied = SecondPartialGate.Review(
      workflowID: "leaf",
      bundle: review.bundle,
      layout: review.layout,
      generation: UUID(),
      runnableOwners: ["leaf"],
    )
    let unavailable = try #require(SecondPartialGate(workflow, rules: rules, layout: layout, review: denied))
    #expect(unavailable.receive(path[0], at: .zero, review: denied) == .unavailable)
    let solo = try #require(SecondPartialGate(workflow, rules: [rules[0]], layout: layout, review: review))
    #expect(solo.receive(path[0], at: .zero, review: review) == .unavailable)
    var original = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    #expect(original.receive(path[0], at: .zero, frontmostBundleIdentifier: review.bundle) == .partial)
    #expect(original
      .receive(path[2], at: .milliseconds(57), frontmostBundleIdentifier: review.bundle) == .exact("owner"))
  }

  @Test func `saved second delay is independent of the owner and repeat is never inferred`() throws {
    var row = workflow
    row
      .trigger =
      LegacyJSON(
        #"""
        {"keyboardShortcuts":{"allowRepeat":false,"holdDuration":0.1,"shortcuts":[{"key":"a"},{"key":"b"},{"key":"c"}]}}
        """#,
      )
    for elapsed in [113, 114] {
      let gate = try #require(SecondPartialGate(row, rules: rules, layout: layout, review: review))
      #expect(gate.receive(path[0], at: .zero, review: review) == .partial)
      #expect(gate.receive(path[1], at: .milliseconds(57), review: review) == .partial)
      #expect(gate
        .receive(path[2], at: .milliseconds(57 + elapsed), review: review) ==
        (elapsed == 114 ? .exact("leaf") : .unavailable))
    }
    row
      .trigger =
      LegacyJSON(#"{"keyboardShortcuts":{"holdDuration":0.05,"shortcuts":[{"key":"a"},{"key":"b"},{"key":"c"}]}}"#)
    #expect(SecondPartialGate(row, rules: rules, layout: layout, review: review) == nil)
  }

  @Test func `native three-key claim retains its own hold and requires explicit no-repeat`() throws {
    var row = workflow
    row.trigger = nil
    row.keyboardBinding = .init(
      shortcuts: [.init(key: "a"), .init(key: "b"), .init(key: "c")], allowRepeat: false, holdDuration: 0.1,
    )
    let gate = try #require(SecondPartialGate(row, rules: rules, layout: layout, review: review))
    #expect(gate.receive(path[0], at: .zero, review: review) == .partial)
    #expect(gate.receive(path[1], at: .milliseconds(57), review: review) == .partial)
    #expect(gate.receive(path[2], at: .milliseconds(170), review: review) == .unavailable)
    row.keyboardBinding?.allowRepeat = nil
    #expect(SecondPartialGate(row, rules: rules, layout: layout, review: review) == nil)
  }

  @Test func `ambiguous archived and native paths cannot complete the same reserved leaf`() throws {
    var row = workflow
    row.keyboardBinding = try #require(try workflow.resolvedKeyboardBinding())
    #expect(SecondPartialGate(row, rules: rules, layout: layout, review: review) == nil)
    row.keyboardBinding = nil
    let source = try #require(workflow.trigger?.source)
    row.trigger = LegacyJSON(source.replacingOccurrences(of: #""key":"a""#, with: #""key":"b","key":"a""#))
    #expect(SecondPartialGate(row, rules: rules, layout: layout, review: review) == nil)
  }
}
