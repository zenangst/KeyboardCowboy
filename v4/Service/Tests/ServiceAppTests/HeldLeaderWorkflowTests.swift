#if DEBUG
import AppKit
import Commands
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
struct HeldLeaderWorkflowTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil), arguments: [false, true])
  func `daily held bindings dispatch the saved keyboard payloads in order`(rekey: Bool) async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    let url = URL(filePath: path)
    let bytes = try Data(contentsOf: url)
    var file = try #require(ConfigurationReader.parse(bytes).file)
    try #require(file.schemaVersion == ConfigurationFile.nativeVersion && file.requiresActivationReview)
    let routes = file.keyboardSequenceActivations().filter { $0.sequence.heldLeader == true }
    let root = try #require(routes.first?.sequence.chords.first?.keyCode)
    let ids = Set(routes.map(\.workflowID))
    try #require(ids.count == 13 && routes.count == ids.count && file.configurations.count == 1)
    let group = try #require(file.configurations[0].groups.first { Set($0.workflows.map(\.id)) == ids })
    let expected = try routes.map { route in
      let row = try #require(group.workflows.first { $0.id == route.workflowID })
      try #require(row.commands.count == 1 && row.commands[0].legacyPayload == nil)
      return try #require(row.commands[0].editableKeyboardSequence)
    }
    var keys = try routes.map { route in
      let chords = route.sequence.chords
      try #require(chords.count == 2 && chords[0].keyCode == root && chords.allSatisfy { $0.modifiers.isEmpty })
      return chords[1].keyCode
    }
    // Simulate approval only for the isolated keyboard-only group, never the stored snapshot.
    file.configurations[0].groups = [group]
    if rekey {
      let sequence = routes[0].sequence
      let target = ConfigurationWriter.WorkflowAddress(
        configurationID: file.configurations[0].id, groupID: group.id, workflowID: routes[0].workflowID,
      )
      try #require(!keys.contains(35))
      keys[0] = 35
      try file.setKeyboardSequence(at: target, sequence: .init(
        chords: [sequence.chords[0], .init(keyCode: 35, modifiers: [])], heldLeader: true,
        minimumHoldMilliseconds: sequence.minimumHoldMilliseconds, allowRepeat: sequence.allowRepeat,
      ), layout: KeyCodeSystem.Layout.ShortcutLookup.current())
    }
    file.requiresActivationReview = false
    let fixture = Playback(target: RepeatTestApplication(), root: root, layout: try .current())
    let keyboard = fixture.makeKeyboard()
    let runtime = makeHeldLeaderWorkflowRuntime(target: fixture.target, keyboard: keyboard)
    let runner = fixture.makeRunner()
    defer { keyboard.stop(); runtime.stop(); runner.stop() }
    try fixture.bind(ConfigurationReader.parse(file.encoded()), runner: runner, keyboard: keyboard)
    fixture.secure = false
    try await fixture.heldPress(keys, expectMatches: true)
    let deadline = ContinuousClock.now + .seconds(2)
    while fixture.payloads.count < expected.count, ContinuousClock.now < deadline { await Task.yield() }
    #expect(fixture.dispatched == routes.map(\.workflowID))
    #expect(fixture.payloads == expected)
    #expect(fixture.replayed.isEmpty)
    #expect(try Data(contentsOf: url) == bytes)
  }

  @Test func `the minimum hold and sequence timeout are independent`() {
    let root = KeyboardTriggers.Signature(keyCode: 32, flags: 0)
    let leaf = KeyboardTriggers.Signature(keyCode: 8, flags: 0)
    var matcher = KeyboardActivation.MatchingSession(rules: [
      .init(
        workflowID: "row",
        signature: root,
        continuation: [leaf],
        holdDuration: .milliseconds(100),
        leaderKey: true,
      ),
    ])
    #expect(matcher.decide(root, at: .zero, pid: 42, bundleID: nil).match == .partial)
    #expect(matcher.decide(leaf, at: .milliseconds(99), pid: 42, bundleID: nil).match == .noMatch)
    #expect(matcher.decide(root, at: .seconds(1), pid: 42, bundleID: nil).match == .partial)
    #expect(matcher.decide(leaf, at: .seconds(2), pid: 42, bundleID: nil).match == .exact("row"))
    #expect(matcher.decide(leaf, at: .seconds(5), pid: 42, bundleID: nil).match == .exact("row"))
    #expect(matcher.decide(leaf, at: .seconds(6), pid: 43, bundleID: nil).match == .noMatch)
  }

  @Test(arguments: ["g", "'"], [false, true])
  func `saved bindings use ordinary rows`(leader: String, inPreviouslyImportedFile: Bool) async throws {
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let root = try UInt16(#require(layout.keyCode(for: leader)))
    let labels = leader == "'" ? Array("qweasdzxc") : Array("huirasdxc")
    let inputs = try labels.map { label in try UInt16(#require(layout.keyCode(for: String(label)))) }
    let keypad: [UInt16] = [83, 84, 85, 86, 87, 88, 89, 91, 92]
    let other = [("j", "j"), ("k", "k"), ("f", "0"), ("v", "0")]
    let archived = [(String(labels[0]), "2")] + other
    let source = makeHeldLeaderWorkflowSource(archived: archived, leader: leader)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(draft.document.file)
    #expect(draft.requiresSeparateActivationReview)
    let legacy = try #require(file.keyboardSequenceActivations().first)
    #expect(legacy.sequence.heldLeader == true && legacy.sequence.minimumHoldMilliseconds == 92)
    if inPreviouslyImportedFile {
      try restoreMarkers(&file, archived: archived, layout: layout, leader: leader, root: root)
    }
    let layerURL = url.appendingPathExtension("layer.json")
    let layer = ModifierRemapping.LayerDocument(mapping: .init(
      isEnabled: true,
      sourceKeyCode: root,
      holdMilliseconds: 200,
      bindings: zip(inputs, keypad).map { .init(sourceKeyCode: $0, targetKeyCode: $1) },
    ))
    let archivedData = try JSONEncoder().encode(layer)
    try archivedData.write(to: layerURL, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: layerURL) }
    try importLayer(&file, layerURL: layerURL, layout: layout)
    try verifyLayer(file, layout: layout, root: root, keypad: keypad, label: labels[0])
    file.requiresActivationReview = false
    let document = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let target = try #require(NSWorkspace.shared
      .runningApplications
      .first { $0.launchDate != nil && !$0.isTerminated && $0.processIdentifier != getpid() })
    let fixture = Playback(target: target, root: root, layout: layout)
    let keyboard = fixture.makeKeyboard()
    let runtime = makeHeldLeaderWorkflowRuntime(target: target, keyboard: keyboard)
    defer { keyboard.stop(); runtime.stop() }
    let runner = fixture.makeRunner()
    defer { runner.stop() }
    fixture.bind(document, runner: runner, keyboard: keyboard)
    try await fixture.verifyKeypad(inputs, keypad: keypad)
    try await fixture.verifyEdits(file, inputs: inputs, other: other, keypad: keypad) { updated in
      fixture.bind(updated, runner: runner, keyboard: keyboard)
    }
    #expect(try Data(contentsOf: layerURL) == archivedData)
  }

  private func verifyLayer(
    _ imported: ConfigurationFile, layout: KeyCodeSystem.Layout.ShortcutLookup, root: UInt16,
    keypad: [UInt16], label: Character,
  ) throws {
    var file = imported
    let rows = file.configurations[0].groups.flatMap(\.workflows)
    #expect(file.configurations[0].groups.map(\.workflows.count) == [5, 8])
    #expect(rows[0].id == "row-\(label)" && rows[0].commands[0].id == "step-\(label)" && rows[0].commands[0]
      .legacyPayload == nil)
    #expect(rows.compactMap { $0.commands.first?.editableKeyboardSequence?.keys.first?.keyCode } == keypad)
    #expect(file.requiresActivationReview && file.migratedLayerSource == root)
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardSequence) {
      try file.importHeldKeyBindings(
        source: root,
        bindings: [(UInt16(#require(layout.keyCode(for: String(label)))), 83)],
        enabled: true,
        in: ("c", "more"),
        layout: layout,
      )
    }
  }

  private func restoreMarkers(
    _ file: inout ConfigurationFile, archived: [(String, String)], layout: KeyCodeSystem.Layout.ShortcutLookup,
    leader: String, root: UInt16,
  ) throws {
    for index in archived.indices {
      file.configurations[0].groups[0].workflows[index].keyboardSequenceActivation = nil
      guard index > 0 else { continue }

      let (key, output) = archived[index]
      let code = try #require(layout.keyCode(for: key)), target = try #require(layout.keyCode(for: output))
      let flags = CGEventFlags.maskNonCoalesced.rawValue
      let marker = #"""
      {"keys":[{"display":"\#(leader)","code":\#(root),"flags":\#(flags)},{"display":"\#(key)","code":\#(code),\#
      "flags":\#(flags)}],"replacement":{"display":"\#(output)","code":\#(target),"flags":\#(flags)}}
      """#
      file.configurations[0].groups[0].workflows[index].reviewedQuoteLayerTap = try JSONDecoder().decode(
        ConfigurationFile.ImportedKeyboardRoute.self,
        from: Data(marker.utf8),
      )
    }
  }

  private func importLayer(
    _ file: inout ConfigurationFile, layerURL: URL, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    let mapping = try #require(try ModifierRemapping.LayerDocumentStore.load(from: layerURL).document.mapping)
    try file.importHeldKeyBindings(
      source: mapping.sourceKeyCode,
      bindings: mapping.bindings.map { ($0.sourceKeyCode, $0.targetKeyCode) },
      enabled: mapping.isEnabled,
      in: ("c", "more"),
      layout: layout,
    )
  }
}

extension HeldLeaderWorkflowTests {
  @MainActor private final class Playback {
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
      return tap.deliver(type: type, event: event) == nil
    }

    func verifyKeypad(_ inputs: [UInt16], keypad: [UInt16]) async throws {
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
      #expect(try consumed(leaf, .keyDown))
      #expect(try consumed(leaf, .keyDown, repeated: true))
      #expect(try consumed(leaf, .keyUp))
      #expect(try consumed(extra, .keyDown))
      #expect(try consumed(extra, .keyUp))
      for key in remaining {
        #expect(try consumed(key, .keyDown))
        if key == remaining.last { #expect(try consumed(root, .keyUp)) }
        #expect(try consumed(key, .keyUp))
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

  private func makeHeldLeaderWorkflowSource(
    archived: [(String, String)],
    leader: String,
  ) -> String {
    let workflows = archived.map { key, output in
      #"""
      {"id":"row-\#(key)","name":"Example","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"\#(leader)"},\#
      {"key":"\#(key)"}],"allowRepeat":false,"holdDuration":0.08,"keepLastPartialMatch":true}},\#
      "commands":[{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,\#
      "keyboardShortcuts":[{"key":"\#(output)"}]}}},"meta":{"id":"step-\#(key)","name":"Send","enabled":true}}}]}
      """#
    }
    return #"""
    [{"id":"c","name":"Example","userModes":[],"groups":[{"id":"original","name":"Original",\#
    "workflows":[\#(workflows.joined(separator: ","))]},{"id":"more","name":"More","workflows":[]}]}]
    """#
  }

  private func makeHeldLeaderWorkflowRuntime(
    target: NSRunningApplication,
    keyboard: KeyboardActivation,
  ) -> ModifierRemapRuntime {
    let host = ModifierRemapRuntime.Host(
      hasAccess: { true },
      secureInput: { false },
      keyHeld: { _ in false },
      frontmost: { ModifierRemapRuntime.target(for: target) },
      notifications: .init(),
      postSystem: { _, _ in Issue.record("Unexpected modifier output") },
    )
    let runtime = ModifierRemapRuntime(keyboard: keyboard, host: host, isV3Running: { false })
    var rule = ModifierRemapping.Document.WorkflowHold()
    rule.isEnabled = true
    runtime.applyWorkflowHold(rule)
    return runtime
  }
}
#endif
