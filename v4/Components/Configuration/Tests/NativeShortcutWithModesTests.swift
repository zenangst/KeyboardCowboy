@testable import Configuration
import Foundation
import Testing

@Test func `disabled groups permit native shortcut editing without installing routes`() throws {
  var file = try #require(EditorFixture.snapshot().file)
  file.schemaVersion = ConfigurationFile.nativeVersion
  file.configurations[0].userModes = LegacyJSON("[]")
  file.configurations[0].groups[0].isEnabled = false
  let target = EditorFixture.target
  try file.checkKeyboardShortcutEligibility(at: target)
  try file.checkKeyboardSequenceEligibility(at: target)
  var chain = file
  try file.setKeyboardShortcut(at: target, keyCode: 12, modifiers: [.control])
  try chain.setKeyboardSequence(at: target, sequence: .init(chords: [
    .init(keyCode: 12, modifiers: [.control]), .init(keyCode: 7, modifiers: []),
  ]))
  for candidate in [file, chain] {
    let saved = try #require(ConfigurationReader.parse(candidate.encoded()).file)
    #expect(!saved.configurations[0].groups[0].isEnabled)
    #expect(saved.requiresActivationReview)
    #expect(saved.keyboardActivations().isEmpty && saved.keyboardSequenceActivations().isEmpty)
    let row = try saved.workflow(at: target)
    #expect(row.keyboardActivation?.keyCode == 12 || row.keyboardSequenceActivation?.chords.first?.keyCode == 12)
  }
  file.configurations[0].groups[0].workflows.append(.init(
    id: "peer", name: "Peer", isEnabled: true, commands: EditorFixture.Workflow.nextWindow.commands,
    keyboardActivation: .init(keyCode: 12, modifiers: [.control]),
  ))
  #expect(try file.keyboardShortcutConflicts(at: target, keyCode: 12, modifiers: [.control]) == ["peer"])
  #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
    try file.setKeyboardShortcut(at: target, keyCode: 12, modifiers: [.control])
  }
  #expect(!file.configurations[0].groups[0].isEnabled)
}

@Test func `native workflows alongside imported modes can use ordinary chords and chains`() throws {
  var file = try #require(EditorFixture.snapshot().file)
  file.configurations[0].userModes = LegacyJSON("[]")
  file.schemaVersion = ConfigurationFile.nativeVersion
  let target = EditorFixture.target
  let chain = EditorFixture.Chain(chords: [
    .init(keyCode: 12, modifiers: [.control]), .init(keyCode: 7, modifiers: []),
  ])
  var single = file
  try file.setKeyboardSequence(at: target, sequence: chain)
  #expect(file.requiresActivationReview)
  let saved = try ConfigurationReader.parse(file.encoded())
  let routes = try #require(saved.file).keyboardSequenceActivations()
  #expect(routes.map(\.workflowID) == [target.workflowID])
  #expect(routes.first?.sequence.heldLeader != true)
  try single.setKeyboardShortcut(at: target, keyCode: 12, modifiers: [.control])
  #expect(single.keyboardActivations().map(\.workflowID) == [target.workflowID])
  #expect(single.requiresActivationReview)
}

@Test func `ordinary chains in native files with modes still respect peers and group membership`() throws {
  let peer = EditorFixture.Workflow(
    id: "peer", name: "Peer", isEnabled: true, commands: EditorFixture.Workflow.nextWindow.commands,
  )
  var file = try #require(EditorFixture.snapshot(others: [peer]).file)
  file.schemaVersion = ConfigurationFile.nativeVersion
  file.configurations[0].userModes = LegacyJSON("[]")
  let chain = EditorFixture.Chain(chords: [
    .init(keyCode: 12, modifiers: [.control]), .init(keyCode: 7, modifiers: []),
  ])
  let address = ConfigurationWriter.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "peer")
  try file.setKeyboardSequence(at: address, sequence: chain)
  #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
    try file.setKeyboardSequence(at: EditorFixture.target, sequence: chain)
  }
  #expect(file.keyboardSequenceActivations().map(\.workflowID) == ["peer"])
  var legacy = file
  legacy.schemaVersion = ConfigurationFile.currentVersion
  #expect(legacy.keyboardSequenceActivations().isEmpty)
  try file.editWorkflow(at: address) { $0.trigger = LegacyJSON("{}") }
  #expect(file.keyboardSequenceActivations().isEmpty)
  try file.editWorkflow(at: address) { $0.trigger = nil }
  file.configurations[0].groups[0].userModes = LegacyJSON("[]")
  #expect(file.keyboardSequenceActivations().isEmpty)
}
