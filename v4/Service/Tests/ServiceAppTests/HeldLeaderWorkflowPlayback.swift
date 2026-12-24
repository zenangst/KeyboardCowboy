#if DEBUG
import AppKit
import Carbon
import Commands
@testable import Configuration
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

extension HeldLeaderWorkflowTests {
  @MainActor final class Playback {
    let target: NSRunningApplication
    let root: UInt16
    let layout: KeyCodeSystem.Layout.ShortcutLookup
    init(target: NSRunningApplication, root: UInt16, layout: KeyCodeSystem.Layout.ShortcutLookup) {
      self.target = target
      self.root = root
      self.layout = layout
    }

    var context: MachPortSystem.EventTap.Context?
    var replayed: [CGEventType] = []
    var secure = true
    var outputs: [UInt16] = []
    var payloads: [Command.KeyboardSequence] = []
    var dispatched: [String] = []
    var afterEvent: () -> Void = {}
    func makeKeyboard() -> KeyboardActivation {
      KeyboardActivation(
        makeRemapTap: { signature, handler, disrupted in
          .init(
            syntheticSignature: signature,
            handler: handler,
            onDisruption: disrupted,
            operations: .init(start: { [self] _, _, tap in context = tap; return tap }, stop: { _, _, _ in }),
          )
        },
        frontmost: { [self] in target },
        canPost: { true },
        hasAccess: { true },
        secureInput: { [self] in secure },
        postReplay: { [self] event, pid in
          #expect(event.getIntegerValueField(.keyboardEventKeycode) == root && pid == target.processIdentifier)
          replayed.append(event.type)
        },
      )
    }

    func makeRunner() -> ServiceRunner {
      ServiceRunner(
        frontmostApplication: { [self] in target },
        hasAccessibility: { true },
        canPost: { true },
        recordAction: { [self] action in
          guard case let .keyboardSequence(sequence) = action else {
            Issue.record("Expected ordinary sent keystrokes")
            return
          }

          payloads.append(sequence)
          if let key = sequence.keys.first {
            outputs.append(key.keyCode)
          } else if let label = sequence.layoutPlayback?.keys.first?.label, let code = layout.keyCode(for: label) {
            outputs.append(UInt16(code))
          } else { Issue.record("Missing key output") }
        },
        openEditor: { Issue.record("Unexpected editor launch") },
      )
    }

    func bind(_ document: ConfigurationDocument, runner: ServiceRunner, keyboard: KeyboardActivation) {
      runner.loadConfiguration(document)
      keyboard.replace(
        from: document,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { [self] id, pid in
          dispatched.append(id)
          do {
            #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
          } catch { Issue.record(error) }
        },
      )
    }

    func consumed(_ key: UInt16, _ type: CGEventType, repeated: Bool = false, source: Int64 = 0) throws -> Bool {
      let tap = try #require(context)
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type == .keyDown))
      event.flags = .maskNonCoalesced
      event.setIntegerValueField(.eventSourceUnixProcessID, value: source)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(target.processIdentifier))
      let consumed = tap.deliver(type: type, event: event) == nil
      afterEvent()
      return consumed
    }

    func verifyFnQuoteDoesNotStartLayer(
      runtime: ModifierRemapRuntime,
      keyboard: KeyboardActivation,
      quoteInput: UInt16,
      expected: ModifierRemapping.Document.DualRoleRule.ShortcutOverride,
    ) throws {
      let source = UInt16(kVK_ANSI_S)
      #expect(try consumed(source, .keyDown))
      runtime.multiTimer?.cancel()
      runtime.multiTimer = nil
      _ = runtime.multiInput.advance(to: runtime.epoch.duration(to: runtime.clock.now) + .milliseconds(100))
      #expect(runtime.multiInput.shortcutOverride(for: quoteInput) == .matched(expected))
      #expect(keyboard.pressedLeader == nil)
      #expect(try consumed(quoteInput, .keyDown) == false)
      _ = try consumed(quoteInput, .keyUp)
      #expect(try consumed(source, .keyUp))
      #expect(keyboard.pressedLeader == nil)
      #expect(outputs.isEmpty)
    }

    func verifyKeypad(
      _ inputs: [UInt16], keypad: [UInt16], reverseSourceRelease: Bool,
    ) async throws {
      let leaf = inputs[0], extra = inputs[1], remaining = inputs.dropFirst(2)
      #expect(try !consumed(root, .keyDown))
      #expect(try !consumed(root, .keyUp))
      secure = false
      #expect(try !consumed(root, .keyDown, source: 99))
      #expect(try consumed(root, .keyDown))
      #expect(try !consumed(root, .keyUp, source: 99))
      #expect(try consumed(root, .keyUp))
      #expect(replayed == [.keyDown, .keyUp])
      #expect(try consumed(root, .keyDown))
      #expect(try consumed(root, .keyDown, repeated: true))
      if root == UInt16(kVK_ANSI_Quote) { try await Task.sleep(for: .milliseconds(110)) }
      #expect(try consumed(leaf, .keyDown))
      #expect(try consumed(leaf, .keyDown, repeated: true))
      #expect(try consumed(leaf, .keyUp))
      #expect(try consumed(extra, .keyDown))
      #expect(try consumed(extra, .keyUp))
      if root == UInt16(kVK_ANSI_Quote) {
        for key in inputs.dropFirst(2).prefix(1) {
          #expect(try consumed(key, .keyDown))
          #expect(try consumed(key, .keyUp))
        }
        let sources = Array(inputs.dropFirst(3).prefix(2))
        for key in sources { #expect(try consumed(key, .keyDown)) }
        try await Task.sleep(for: .milliseconds(110))
        for key in reverseSourceRelease ? sources.reversed() : sources {
          #expect(try consumed(key, .keyUp))
        }
        for key in inputs.dropFirst(5) {
          #expect(try consumed(key, .keyDown))
          if key == inputs.last { #expect(try consumed(root, .keyUp)) }
          #expect(try consumed(key, .keyUp))
        }
      } else {
        for key in remaining {
          #expect(try consumed(key, .keyDown))
          if key == remaining.last { #expect(try consumed(root, .keyUp)) }
          #expect(try consumed(key, .keyUp))
        }
      }
      #expect(try !consumed(extra, .keyDown, repeated: true))
      let deadline = ContinuousClock.now + .seconds(2)
      while outputs.count < keypad.count + 1, ContinuousClock.now < deadline { await Task.yield() }
      #expect(outputs == [83] + keypad)
      #expect(replayed == [.keyDown, .keyUp])
    }

    func heldPress(_ keys: [UInt16], expectMatches: Bool) async throws {
      try #require(try consumed(root, .keyDown))
      try await Task.sleep(for: .milliseconds(115))
      for key in keys {
        #expect(try consumed(key, .keyDown) == expectMatches)
        #expect(try consumed(key, .keyUp) == expectMatches)
      }
      #expect(try consumed(root, .keyUp))
    }

    func verifyEdits(
      _ initial: ConfigurationFile, inputs: [UInt16], other: [(String, String)], keypad: [UInt16],
      bind: (ConfigurationDocument) -> Void,
    ) async throws {
      var file = initial
      let leaf = inputs[0], extra = inputs[1]
      let rows = file.configurations[0].groups.flatMap(\.workflows)
      let otherInputs = try other.map { pair in try UInt16(#require(layout.keyCode(for: pair.0))) }
      let otherOutputs = try other.map { pair in try UInt16(#require(layout.keyCode(for: pair.1))) }
      try await heldPress(otherInputs, expectMatches: true)
      let completed = ContinuousClock.now + .seconds(2)
      while outputs.count < 14, ContinuousClock.now < completed { await Task.yield() }
      #expect(Array(dispatched.suffix(4)) == other.map { "row-\($0.0)" })
      #expect(outputs == [83] + keypad + otherOutputs)

      // Disable and delete one archived continuation and one keypad continuation each.
      let accepted = dispatched
      for (group, id, remove) in [
        ("original", "row-j", false),
        ("original", "row-f", true),
        ("original", rows[0].id, false),
        ("more", rows[5].id, true),
      ] {
        let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: group, workflowID: id)
        if remove {
          try file.removeWorkflow(at: address)
        } else { try file.setWorkflowEnabled(false, at: address) }
      }
      file.requiresActivationReview = false
      try bind(ConfigurationReader.parse(JSONEncoder().encode(file)))
      for key in [otherInputs[0], otherInputs[2], leaf, extra] {
        try await heldPress([key], expectMatches: false)
      }
      try await heldPress([otherInputs[1]], expectMatches: true)
      let drained = ContinuousClock.now + .seconds(2)
      while outputs.count < 15, ContinuousClock.now < drained { await Task.yield() }
      #expect(dispatched == accepted + ["row-k"])
      #expect(outputs == [83] + keypad + otherOutputs + [otherOutputs[1]])
    }
  }
}

#endif
