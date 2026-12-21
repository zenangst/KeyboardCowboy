import Commands
@testable import Configuration
import Foundation
import Testing

private typealias Writer = ConfigurationWriter
private typealias Row = ConfigurationDocument.CommandRow
private typealias Key = Command.KeyboardSequence.Key

private let address = Writer.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "workflow")
private let originalKeys: [Key] = [.init(keyCode: 0, modifiers: [.shift, .control]), .init(keyCode: 11)]
private let proposedKeys: [Key] = [.init(keyCode: 11), .init(keyCode: 0, modifiers: [.option]), .init(keyCode: 11)]
private let metadata = Command.Metadata(
  delay: 125, id: "playback", name: "Playback", notification: .capsule, variableName: "result",
)

@Test(arguments: [false, true])
func `creating sent keystrokes appends runnable playback without changing activation`(
  hasActivation: Bool,
) async throws {
  let original = try snapshot(commands: [playbackRow()], hasActivation: hasActivation)
  let edit = try await Writer.prepareEdit(in: original) {
    try $0.setSentKeystrokes(at: address, commandID: nil, keys: proposedKeys)
  }
  var file = try #require(edit.document.file)
  let workflow = try file.workflow(at: address)
  let added = try #require(workflow.commands.last)
  let command = try #require(added.editableKeyboardSequence)
  #expect(workflow.commands.count == 2)
  #expect(UUID(uuidString: added.id) != nil)
  #expect(added.id == command.meta.id)
  #expect(added.name == "Play Keyboard Shortcuts")
  #expect(added.name == command.meta.name)
  #expect(added.isEnabled == true)
  #expect(added.kind == "keyboardSequence")

  guard case let .steps(steps) = workflow.executionSupport, case let .keyboardSequence(playback) = steps.last else {
    Issue.record("Expected the appended command to be runnable playback")
    return
  }

  #expect(playback.keys == proposedKeys)
  #expect(file.requiresActivationReview == hasActivation)
  try file.editWorkflow(at: address) { $0.commands.removeLast() }
  file.requiresActivationReview = false
  #expect(try file.encoded() == original.source)
}

@Test(arguments: [false, true])
func `editing sent keystrokes only replaces the keys and uses the saved revision`(hasActivation: Bool) async throws {
  let row = playbackRow()
  let neighbor = Row(
    id: "other",
    name: "Other",
    isEnabled: false,
    kind: "opaque",
    content: .unsupported,
    legacyPayload: LegacyJSON(#"{"future":{"value":123456789012345678901234567890}}"#),
  )
  let original = try snapshot(commands: [neighbor, row], hasActivation: hasActivation)
  let noOp = try await Writer.prepareEdit(in: original) {
    try $0.setSentKeystrokes(at: address, commandID: row.id, keys: originalKeys)
  }
  #expect(noOp.document.source == original.source)

  let edit = try await Writer.prepareEdit(in: original) {
    try $0.setSentKeystrokes(at: address, commandID: row.id, keys: proposedKeys)
  }
  var expected = try #require(original.file)
  try expected.editWorkflow(at: address) {
    $0.commands[1] = playbackRow(keys: proposedKeys)
  }
  expected.requiresActivationReview = hasActivation
  #expect(try edit.document.source == (expected.encoded()))
  let file = try #require(edit.document.file)
  let workflow = try file.workflow(at: address)
  guard case let .steps(steps) = workflow.executionSupport, case let .keyboardSequence(command) = steps.first else {
    Issue.record("Expected saved keystrokes to remain runnable manually")
    return
  }

  #expect(command.keys == proposedKeys)
  #expect(command.meta == metadata)
  #expect(file.keyboardSequenceActivations().isEmpty)

  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  try original.source.write(to: location.url)
  try Writer.save(edit, at: location)
  #expect(throws: Writer.SaveError.conflict) { try Writer.save(noOp, at: location) }
  #expect(try ConfigurationReader.load(from: location.url).source == edit.document.source)
}

@Test(arguments: [
  [],
  [.init(keyCode: 128)],
  [.init(keyCode: 59)],
  [.init(keyCode: 0, modifiers: [.control, .control])],
  [Key](repeating: .init(keyCode: 0), count: 33),
] as [[Key]])
private func `sent keystrokes reject input outside playback limits`(keys: [Key]) async throws {
  let original = try snapshot(commands: [playbackRow()])
  for commandID in [nil, "playback"] {
    await #expect(throws: Writer.SaveError.invalidSentKeystrokes) {
      try await Writer.prepareEdit(in: original) {
        try $0.setSentKeystrokes(at: address, commandID: commandID, keys: keys)
      }
    }
  }
}

@Test func `sent keystrokes cannot rewrite legacy, invalid, or ambiguous commands`() async throws {
  let row = playbackRow()
  var legacy = row
  legacy.legacyPayload = LegacyJSON(#"{"keyboardSequence":{"keys":[{"keyCode":0,"duration":150}]}}"#)
  let invalid = playbackRow(keys: [])
  let legacyKind = playbackRow(kind: "keyboardCommand")
  #expect(legacy.editableKeyboardSequence == nil)
  #expect(invalid.editableKeyboardSequence == nil)
  #expect(legacyKind.editableKeyboardSequence == nil)
  #expect(playbackRow(kind: nil).editableKeyboardSequence?.keys == originalKeys)

  for commands in [[legacy], [legacyKind], [invalid], [row, row], []] {
    let original = try snapshot(commands: commands)
    await #expect(throws: Writer.SaveError.unsupportedSentKeystrokes) {
      try await Writer.prepareEdit(in: original) {
        try $0.setSentKeystrokes(at: address, commandID: row.id, keys: proposedKeys)
      }
    }
  }
}

private func playbackRow(keys: [Key] = originalKeys, kind: String? = "keyboardSequence") -> Row {
  .init(
    id: "playback",
    name: "Send Keys",
    isEnabled: nil,
    kind: kind,
    content: .keyboardSequence(.init(keys: keys, meta: metadata)),
  )
}

private func snapshot(commands: [Row], hasActivation: Bool = false) throws -> ConfigurationDocument {
  let workflow = ConfigurationDocument.Workflow(
    id: address.workflowID, name: "Playback", isEnabled: true, commands: commands, execution: "serial",
    keyboardSequenceActivation: hasActivation ? .init(chords: [
      .init(keyCode: 12, modifiers: [.control]), .init(keyCode: 3, modifiers: []),
    ]) : nil,
    keyboardShortcuts: LegacyJSON(#"[{"legacy":"untouched"}]"#),
    metadata: LegacyJSON(#"{"workflowSetting":true}"#),
  )
  let group = ConfigurationDocument.Group(
    id: address.groupID, name: "Group", symbol: "keyboard", color: "#5783D0", isEnabled: true, workflows: [workflow],
  )
  let file = ConfigurationFile(
    configurations: [.init(id: address.configurationID, name: "Configuration", groups: [group])],
    requiresActivationReview: false,
  )
  return try ConfigurationReader.parse(file.encoded())
}
