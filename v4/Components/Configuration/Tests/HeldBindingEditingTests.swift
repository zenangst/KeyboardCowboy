@testable import Configuration
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Testing

@MainActor
struct HeldBindingEditingTests {
  typealias Sequence = ConfigurationDocument.Workflow.KeyboardSequenceActivation
  private let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")

  private func fixture() throws -> ConfigurationFile {
    let row = ConfigurationDocument.Workflow(id: "w", name: "Held", isEnabled: true, commands: [])
    let group = ConfigurationDocument.Group(id: "g", name: "", symbol: "", color: "", isEnabled: true, workflows: [row])
    var file = ConfigurationFile(configurations: [.init(id: "c", name: "", groups: [group])])
    file.schemaVersion = ConfigurationFile.nativeVersion
    try file.setSentKeystrokes(at: address, commandID: nil, keys: [.init(keyCode: 83)])
    try file.editWorkflow(at: address) {
      $0.keyboardBinding = .init(
        shortcuts: [.init(key: "g", id: "root"), .init(key: "a", id: "leaf")],
        allowRepeat: false, keepLastPartialMatch: true, holdDuration: 0.1,
      )
      $0.keyboardSequenceActivation = .init(
        chords: [.init(keyCode: 5, modifiers: []), .init(keyCode: 0, modifiers: [])],
        heldLeader: true, allowRepeat: true,
      )
    }
    file.requiresActivationReview = false
    return file
  }

  @Test func `held claims distinguish omitted modifiers from explicit empty modifiers`() throws {
    let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    var file = try fixture()
    try #require(file.originalHeldRoutes(0, layout: layout)["w"] != nil)
    try file.editWorkflow(at: address) { $0.keyboardBinding?.shortcuts[1].modifiers = [] }
    #expect(file.originalHeldRoutes(0, layout: layout)["w"] == nil)
  }

  @Test func `clearing a held binding removes its typed and explicit claims together`() throws {
    let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    var file = try fixture()
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardSequence) {
      try file.clearKeyboardSequence(at: address)
    }
    try file.clearBinding(at: address, layout: layout)
    let saved = try #require(ConfigurationReader.parse(file.encoded()).file)
    let row = try saved.workflow(at: address)
    #expect(row.keyboardBinding == nil && row.keyboardSequenceActivation == nil)
    #expect(saved.requiresActivationReview && saved.keyboardSequenceActivations().isEmpty)
    #expect(row.commands.count == 1)
  }

  @Test(arguments: [true, false])
  func `held edits synchronize the root and leaf and preserve override metadata`(root: Bool) throws {
    let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    var file = try fixture()
    let sequence = Sequence(chords: [
      .init(keyCode: root ? 2 : 5, modifiers: []), .init(keyCode: root ? 0 : 2, modifiers: []),
    ], heldLeader: true, allowRepeat: true)
    try file.setKeyboardSequence(at: address, sequence: sequence, layout: layout)
    let saved = try #require(ConfigurationReader.parse(file.encoded()).file)
    let row = try saved.workflow(at: address)
    #expect(row.keyboardBinding?.shortcuts.map(\.key) == (root ? ["d", "a"] : ["g", "d"]))
    #expect(row.keyboardBinding?.shortcuts.compactMap(\.id) == ["root", "leaf"])
    #expect(row.keyboardBinding?.allowRepeat == false && row.keyboardBinding?.holdDuration == 0.1)
    #expect(row.keyboardSequenceActivation?.allowRepeat == true && saved.requiresActivationReview)
    #expect(saved.keyboardSequenceActivations().first?.sequence.chords.map(\.keyCode) == sequence.chords.map(\.keyCode))
  }

  @Test func `held rekey rejects missing layout and withheld claims without mutation`() throws {
    let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    var file = try fixture()
    let sequence = Sequence(chords: [
      .init(keyCode: 5, modifiers: []), .init(keyCode: 2, modifiers: []),
    ], heldLeader: true)
    let before = try file.encoded()
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardSequence) {
      try file.setKeyboardSequence(at: address, sequence: sequence)
    }
    #expect(try file.encoded() == before)
    file.configurations[0].groups[0].shortcutReservations = [.init(
      id: "reserved", position: 1, isEnabled: true, trigger: nil,
      keyboardBinding: .init(shortcuts: [.init(key: "g"), .init(key: "d")]), generatedModifiers: nil,
    )]
    let reserved = try file.encoded()
    #expect(throws: ConfigurationWriter.SaveError.self) {
      try file.setKeyboardSequence(at: address, sequence: sequence, layout: layout)
    }
    #expect(try file.encoded() == reserved)
  }

  @Test func `held rekey cannot widen scope or replace a stale physical claim`() throws {
    let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    var file = try fixture()
    let chords = [Sequence.Chord(keyCode: 5, modifiers: []), .init(keyCode: 2, modifiers: [])]
    let sequence = Sequence(chords: chords, heldLeader: true, allowRepeat: true)
    try file.editWorkflow(at: address) {
      $0.keyboardSequenceActivation = .init(
        chords: [.init(keyCode: 5, modifiers: []), .init(keyCode: 0, modifiers: [])],
        bundleIdentifier: "example.app", heldLeader: true, allowRepeat: true,
      )
    }
    let scoped = try file.encoded()
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardSequence) {
      try file.setKeyboardSequence(at: address, sequence: sequence, layout: layout)
    }
    #expect(try file.encoded() == scoped)
    file = try fixture()
    try file.editWorkflow(at: address) { $0.keyboardBinding?.shortcuts[1].key = "s" }
    let stale = try file.encoded()
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardSequence) {
      try file.setKeyboardSequence(at: address, sequence: sequence, layout: layout)
    }
    #expect(try file.encoded() == stale)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil))
  func `isolated held rekey preserves every repeat override and delay`() throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    let file = try #require(ConfigurationReader.parse(Data(contentsOf: URL(filePath: path))).file)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let config = try #require(file.configurations.first)
    let routes = file.keyboardSequenceActivations()
    let ids = Set(routes.map(\.workflowID))
    let group = try #require(config.groups.first { Set($0.workflows.map(\.id)) == ids })
    let repeats = routes.filter { $0.sequence.allowRepeat == true }
    try #require(routes.count == 13 && file.requiresActivationReview)
    let input = URL(filePath: path).deletingLastPathComponent().lastPathComponent
    try #require(input == "pending" || input == "fresh")
    #expect(repeats.count == (input == "pending" ? 9 : 0))
    for route in [repeats.first, routes.first { $0.sequence.allowRepeat != true }].compactMap({ $0 }) {
      let target = ConfigurationWriter.WorkflowAddress(
        configurationID: config.id, groupID: group.id, workflowID: route.workflowID,
      )
      var edited = file
      let original = route.sequence
      let chords = [original.chords[0], Sequence.Chord(keyCode: 35, modifiers: [])]
      try edited.setKeyboardSequence(at: target, sequence: .init(
        chords: chords, heldLeader: true, minimumHoldMilliseconds: original.minimumHoldMilliseconds,
        allowRepeat: original.allowRepeat,
      ), layout: layout)
      let saved = try #require(ConfigurationReader.parse(edited.encoded()).file)
      let row = try saved.workflow(at: target)
      let binding = try #require(row.keyboardBinding)
      let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
      #expect(compiler.signatures(for: binding.savedShortcuts)?.map(\.keyCode) == chords.map(\.keyCode))
      #expect(row.keyboardSequenceActivation?.chords.map(\.keyCode) == chords.map(\.keyCode))
      #expect(saved.requiresActivationReview && row.reviewedQuoteLayerTap == nil)
      let updated = saved.keyboardSequenceActivations()
      #expect(updated.map(\.workflowID) == routes.map(\.workflowID))
      #expect(updated.map(\.sequence.allowRepeat) == routes.map(\.sequence.allowRepeat))
      #expect(updated.map(\.sequence.minimumHoldMilliseconds) == routes.map(\.sequence.minimumHoldMilliseconds))
      try file.verifyClaimPeers(in: saved, excluding: [], layout: layout, heldEdit: route.workflowID)
      try edited.clearBinding(at: target, layout: layout)
      let cleared = try #require(ConfigurationReader.parse(edited.encoded()).file)
      #expect(try !cleared.workflow(at: target).hasTrigger && cleared.requiresActivationReview)
      #expect(ConfigurationFile.sameKeyboardSequenceCoverage(
        routes.filter { $0.workflowID != route.workflowID }, cleared.keyboardSequenceActivations(),
      ))
      try file.verifyClaimPeers(in: cleared, excluding: [route.workflowID], layout: layout, heldEdit: route.workflowID)
    }
  }
}
