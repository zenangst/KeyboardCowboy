@testable import Configuration
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Testing

@MainActor
struct WildcardBindingEditingTests {
  private typealias Chord = ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord
  private let address = EditorFixture.target
  private let layout: KeyCodeSystem.Layout.ShortcutLookup
  private let replacement = Chord(keyCode: 2, modifiers: [.command, .function])

  init() throws {
    layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  }

  @Test(arguments: [false, true])
  func `wildcard prefix edits preserve the complete terminal and keep review pending`(enabled: Bool) throws {
    var file = try fixture(enabled: enabled)
    let original = try file.workflow(at: address)
    let binding = try #require(original.keyboardBinding)
    let unchanged = try file.encoded()
    let prefix = try #require(file.wildcardBindingPrefix(at: address, layout: layout))
    try file.setWildcardBindingPrefix(at: address, chords: prefix, layout: layout)
    #expect(try file.encoded() == unchanged)

    try file.setWildcardBindingPrefix(at: address, chords: [replacement], layout: layout)
    let reopened = try #require(try ConfigurationReader.parse(file.encoded()).file)
    let workflow = try reopened.workflow(at: address)
    let changed = try #require(workflow.keyboardBinding)
    #expect(reopened.configurations[0].groups[0].isEnabled == enabled && workflow.isEnabled == enabled)
    #expect(reopened.configurations[0].groups[0].applicationRule == .allow([EditorFixture.app]))
    #expect(workflow.commands.map(\.id) == original.commands.map(\.id))
    #expect(changed.shortcuts.last == binding.shortcuts.last)
    #expect(changed.shortcuts.first?.id == binding.shortcuts.first?.id)
    #expect(changed.shortcuts.first?.modifiers == [.rightCommand, .function])
    #expect(changed.holdDuration == binding.holdDuration && changed.allowRepeat == binding.allowRepeat)
    #expect(changed.leaderKey == binding.leaderKey && changed.passthrough == binding.passthrough)
    #expect(changed.keepLastPartialMatch == binding.keepLastPartialMatch)
    #expect(reopened.wildcardBindingPrefix(at: address, layout: layout)?.first?.keyCode == 2)
    #expect(reopened.requiresActivationReview && !workflow.hasExplicitActivation)
    #expect(reopened.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  }

  @Test(arguments: [false, true])
  func `wildcard edit rejects a dormant peer or reservation without saving`(reserved: Bool) throws {
    var file = try fixture()
    let binding = KeyboardTriggers.Binding(shortcuts: [.init(key: "d", modifiers: [.rightCommand, .function])])
    if reserved {
      file.configurations[0].groups[0].shortcutReservations = [.init(
        id: "peer", position: 0, isEnabled: true, trigger: nil, keyboardBinding: binding, generatedModifiers: nil,
      )]
    } else {
      file.configurations[0].groups[0].workflows.append(.init(
        id: "peer", name: "Peer", isEnabled: false, commands: [], keyboardBinding: binding,
      ))
    }
    let before = try file.encoded()
    #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
      try file.setWildcardBindingPrefix(at: address, chords: [replacement], layout: layout)
    }
    #expect(try file.encoded() == before)
  }

  @Test(arguments: [false, true])
  func `only a dormant wildcard can leave an occupied prefix without changing the peer`(active: Bool) throws {
    var file = try fixture()
    try file.editWorkflow(at: address) { $0.isEnabled = active }
    let peer = ConfigurationDocument.Workflow(
      id: "peer", name: "Peer", isEnabled: true, commands: [],
      keyboardBinding: .init(shortcuts: [.init(key: "a", modifiers: [.rightCommand, .function])]),
    )
    file.configurations[0].groups[0].workflows.append(peer)
    if active {
      let before = try file.encoded()
      #expect(file.wildcardBindingPrefix(at: address, layout: layout) == nil)
      #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
        try file.setWildcardBindingPrefix(at: address, chords: [replacement], layout: layout)
      }
      #expect(try file.encoded() == before)
      return
    }
    try file.setWildcardBindingPrefix(at: address, chords: [replacement], layout: layout)

    let reopened = try #require(try ConfigurationReader.parse(file.encoded()).file)
    #expect(reopened.configurations[0].groups[0].workflows.last?.keyboardBinding == peer.keyboardBinding)
    #expect(try reopened.workflow(at: address).isEnabled == false)
    #expect(reopened.requiresActivationReview && reopened.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  }

  @Test(arguments: ["unresolved", "invalid-terminal", "marked", "wrong-length", "invalid-chord"])
  func `wildcard edit rejects invalid input without saving`(kind: String) throws {
    var file = try fixture()
    try file.editWorkflow(at: address) { row in
      if kind == "unresolved" { row.keyboardBinding?.shortcuts[0].key = "No such key" }
      if kind == "invalid-terminal" { row.keyboardBinding?.shortcuts[1].modifiers = [.leftShift] }
      if kind == "marked" { row.keyboardActivation = .init(keyCode: 0, modifiers: [.command]) }
    }
    let before = try file.encoded()
    let chords: [Chord] = switch kind {
    case "wrong-length": [replacement, replacement]
    case "invalid-chord": [.init(keyCode: 128, modifiers: [.command])]
    default: [replacement]
    }
    #expect(throws: ConfigurationWriter.SaveError.self) {
      try file.setWildcardBindingPrefix(at: address, chords: chords, layout: layout)
    }
    #expect(try file.encoded() == before)
  }

  private func fixture(enabled: Bool = true) throws -> ConfigurationFile {
    var file = try #require(EditorFixture.snapshot().file)
    file.schemaVersion = ConfigurationFile.nativeVersion
    file.configurations[0].groups[0].isEnabled = enabled
    file.configurations[0].groups[0].applicationScope = .init(.allow([EditorFixture.app]), id: "scope")
    try file.editWorkflow(at: address) {
      $0.isEnabled = enabled
      $0.keyboardBinding = .init(shortcuts: [
        .init(key: "a", id: "prefix", modifiers: [.rightCommand, .function]),
        .init(key: "any", id: "terminal", modifiers: []),
      ], allowRepeat: false, keepLastPartialMatch: true, leaderKey: false, passthrough: true, holdDuration: 0.1)
    }
    return file
  }
}
