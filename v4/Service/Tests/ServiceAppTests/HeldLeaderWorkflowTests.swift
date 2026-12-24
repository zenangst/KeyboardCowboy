#if DEBUG
import AppKit
import Carbon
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
  private struct LayerScenario {
    let url: URL
    let archived: [(String, String)]
    let previouslyImported: Bool
    let layout: KeyCodeSystem.Layout.ShortcutLookup
    let leader: String
    let root: UInt16
    let inputs: [UInt16]
    let keypad: [UInt16]
    let label: Character
  }

  struct SavedBindingScenario {
    let leader: String
    let previouslyImported: Bool
    let reverseSourceRelease: Bool
    static let all = ["g", "'"].flatMap { leader in
      [false, true].flatMap { previouslyImported in
        [false, true].map { reverse in SavedBindingScenario(
          leader: leader, previouslyImported: previouslyImported, reverseSourceRelease: reverse,
        ) }
      }
    }
  }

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

  @Test(arguments: SavedBindingScenario.all)
  func `saved bindings use ordinary rows`(scenario: SavedBindingScenario) async throws {
    let leader = scenario.leader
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
    var file = try await prepareLayerFile(.init(
      url: url, archived: archived, previouslyImported: scenario.previouslyImported,
      layout: layout, leader: leader, root: root, inputs: inputs, keypad: keypad, label: labels[0],
    ))
    let layerURL = url.appendingPathExtension("layer.json")
    let archivedData = try Data(contentsOf: layerURL)
    try verifyLayer(file, layout: layout, root: root, keypad: keypad, label: labels[0])
    file.requiresActivationReview = false
    let document = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let target = try injectedKeyboardTarget()
    let fixture = Playback(target: target, root: root, layout: layout)
    let keyboard = fixture.makeKeyboard()
    let runtime = makeHeldLeaderWorkflowRuntime(target: target, keyboard: keyboard)
    if leader == "'" { try installQuoteLayerRules(on: runtime, fixture: fixture) }
    defer { keyboard.stop(); runtime.stop() }
    let runner = fixture.makeRunner()
    defer { runner.stop() }
    fixture.bind(document, runner: runner, keyboard: keyboard)
    if leader == "'" { try verifyQuoteOverrideDoesNotStartLayer(fixture, runtime: runtime, keyboard: keyboard) }
    try await fixture.verifyKeypad(inputs, keypad: keypad, reverseSourceRelease: scenario.reverseSourceRelease)
    try await fixture.verifyEdits(file, inputs: inputs, other: other, keypad: keypad) { updated in
      fixture.bind(updated, runner: runner, keyboard: keyboard)
    }
    #expect(try Data(contentsOf: layerURL) == archivedData)
  }

  private func prepareLayerFile(
    _ scenario: LayerScenario,
  ) async throws -> ConfigurationFile {
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: scenario.url)
    var file = try #require(draft.document.file)
    #expect(draft.requiresSeparateActivationReview)
    let legacy = try #require(file.keyboardSequenceActivations().first)
    #expect(legacy.sequence.heldLeader == true && legacy.sequence.minimumHoldMilliseconds == 92)
    if scenario.previouslyImported {
      try restoreMarkers(
        &file, archived: scenario.archived, layout: scenario.layout,
        leader: scenario.leader, root: scenario.root,
      )
    }
    let layerURL = scenario.url.appendingPathExtension("layer.json")
    let layer = ModifierRemapping.LayerDocument(mapping: .init(
      isEnabled: true,
      sourceKeyCode: scenario.root,
      holdMilliseconds: 200,
      bindings: zip(scenario.inputs, scenario.keypad).map { .init(sourceKeyCode: $0, targetKeyCode: $1) },
    ))
    try JSONEncoder().encode(layer).write(to: layerURL, options: .withoutOverwriting)
    try importLayer(&file, layerURL: layerURL, layout: scenario.layout)
    try verifyLayer(
      file, layout: scenario.layout, root: scenario.root, keypad: scenario.keypad, label: scenario.label,
    )
    return file
  }

  private func installQuoteLayerRules(on runtime: ModifierRemapRuntime, fixture: Playback) throws {
    let sources = [UInt16(kVK_ANSI_A), UInt16(kVK_ANSI_S)]
    let outputKeys = [UInt16(kVK_ANSI_H), UInt16(kVK_ANSI_J), UInt16(kVK_ANSI_K), UInt16(kVK_ANSI_L)]
    let overrides = outputKeys.map { key in
      ModifierRemapping.Document.DualRoleRule.ShortcutOverride(
        keyCode: key,
        outputKeyCode: [UInt16(kVK_ANSI_H), UInt16(kVK_ANSI_K)].contains(key)
          ? UInt16(kVK_ANSI_Semicolon) : UInt16(kVK_ANSI_Quote),
        modifiers: [.function],
      )
    }
    let rules = try sources.enumerated().map { index, source in
      try #require(ModifierRemapping.Rule(
        source: .keyCode(source), tapKeyCode: source, holdModifier: .leftControl,
        holdDuration: .milliseconds(100), shortcutOverrides: index == 1 ? overrides : [],
      ))
    }
    _ = runtime.multiInput.install(rules)
    fixture.afterEvent = { runtime.multiTimer?.cancel(); runtime.multiTimer = nil }
  }

  private func verifyQuoteOverrideDoesNotStartLayer(
    _ fixture: Playback, runtime: ModifierRemapRuntime, keyboard: KeyboardActivation,
  ) throws {
    let override = ModifierRemapping.Document.DualRoleRule.ShortcutOverride(
      keyCode: UInt16(kVK_ANSI_L), outputKeyCode: UInt16(kVK_ANSI_Quote), modifiers: [.function],
    )
    try fixture.verifyFnQuoteDoesNotStartLayer(
      runtime: runtime, keyboard: keyboard, quoteInput: UInt16(kVK_ANSI_L), expected: override,
    )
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
