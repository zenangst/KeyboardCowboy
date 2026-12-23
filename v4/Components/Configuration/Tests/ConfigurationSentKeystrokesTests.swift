import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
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

@Test func `edited physical playback cannot inherit ambiguous archived identities`() {
  func upgrade(_ original: String, _ keys: [Key]) -> Row? {
    let archive = LegacyJSON("""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[\(original)]}}},
    "meta":{"id":"step","name":"Keys","enabled":true}}}
    """)
    let sequence = Command.KeyboardSequence(keys: keys, meta: .init(id: "step", name: "Keys"))
    return Row(
      id: "step", name: "Keys", isEnabled: true, kind: "keyboardSequence",
      content: .keyboardSequence(sequence), legacyPayload: archive,
    ).migratedKeyboardOutput
  }
  let one = #"{"id":"first","key":"a"}"#
  let two = one + #",{"id":"second","key":"b"}"#
  #expect(upgrade(one, [.init(keyCode: 83)]) != nil)
  #expect(upgrade(one, [.init(keyCode: 83, shortcutID: "other")]) == nil)
  #expect(upgrade(one, originalKeys) == nil)
  #expect(upgrade(two, [.init(keyCode: 83)]) == nil)
  #expect(upgrade(two, originalKeys) == nil)
}

@Test func `stored source upgrade restores missing identity without undoing a destination edit`() throws {
  let archive = LegacyJSON(#"""
  {"keyboardCommand":{"kind":{"inputSource":{"command":{"id":"inner","name":"e\u0301 ","inputSourceId":"old"}}},
  "meta":{"id":"step","name":"Outer","enabled":true}}}
  """#)
  func upgrade(_ id: String? = nil, name: String? = nil) -> Row? {
    let command = Command.InputSource(
      inputSourceID: "edited", meta: .init(id: "step", name: "Outer"), sourceCommandID: id, sourceName: name,
    )
    return Row(
      id: "step", name: "Edited row", isEnabled: false, kind: "keyboardCommand",
      content: .inputSource(command), legacyPayload: archive,
    ).migratedKeyboardOutput
  }
  let saved = try #require(upgrade())
  guard case let .inputSource(source) = saved.content else { Issue.record("Missing source"); return }

  #expect(saved.name == "Edited row" && saved.isEnabled == false && saved.legacyPayload == nil)
  #expect(source.inputSourceID == "edited" && source.meta.name == "Outer")
  #expect(source.sourceCommandID == "inner" && source.sourceName?.utf8.elementsEqual("e\u{301} ".utf8) == true)
  #expect(upgrade("other", name: "e\u{301} ") == nil)
  #expect(upgrade("inner", name: "é ") == nil)
}

@Test func `notified source edit preserves nested name and ID separately from row and metadata`() async throws {
  let source = #"""
  [{"id":"config","name":"C","groups":[{"id":"group","name":"G","workflows":[
  {"id":"workflow","name":"W","disabled":true,"execution":"serial","commands":[
  {"keyboardCommand":{"kind":{"inputSource":{"command":{"id":"inner","name":"e\u0301 ","inputSourceId":"old"}}},
  "meta":{"id":"step","name":"Outer","enabled":true,"notification":"capsule"}}}]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let draft = try await Writer.prepareLegacyImport(from: url)
  var file = try #require(draft.document.file)
  try file.editWorkflow(at: address) { $0.preventsManualExecution = true }
  try file.setInputSource(at: address, commandID: "step", inputSourceID: "new")
  let saved = try #require(ConfigurationReader.parse(file.encoded()).file)
  let workflow = try saved.workflow(at: address)
  let row = workflow.commands[0]
  guard case let .inputSource(command) = row.content else { Issue.record("Missing source"); return }

  #expect(command.sourceCommandID == "inner" && command.sourceName?.utf8.elementsEqual("e\u{301} ".utf8) == true)
  #expect(command.inputSourceID == "new" && command.meta.name == "Outer" && command.meta.notification == .capsule)
  #expect(row.legacyPayload == nil && row.name == "Outer" && row.id == "step" && row.isEffectivelyEnabled)
  #expect(!workflow.isEnabled && !workflow.hasOnlyRepeatableCommands && !workflow.executionSupport.isRunnable)
}

@Test(arguments: ["↩", "⌅"], [true, false])
@MainActor func `a reviewed repeating playback cannot authorize a submission edit`(
  label: String, modifiedFirst: Bool,
) throws {
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let address = EditorFixture.target
  var file = try #require(EditorFixture.snapshot(commands: []).file)
  file.configurations[0].groups[0].rule = .init(#"{"allowedBundleIdentifiers":["org.example.Editor"]}"#)
  file.configurations[0].groups[0].workflows[0].trigger = .init(
    #"{"keyboardShortcuts":{"shortcuts":[{"key":"P","modifiers":["@"]}]}}"#,
  )
  try file.setLayoutPlayback(
    at: address, commandID: nil,
    playback: .init(keys: [.init(label: "a"), .init(label: "b"), .init(label: "←")], iterations: 1),
  )
  try file.importOriginalKeyboardTrigger(at: address, layout: layout)
  file.requiresActivationReview = false
  let reviewed = try #require(file.approvedImportedKeyboardRoutes(layout: layout)[address.workflowID])
  #expect(reviewed.usesPlaybackEdges)
  let id = try file.workflow(at: address).commands[0].id
  var keys = try #require(reviewed.generatedKeyboardSequence?.layoutPlayback?.keys)
  keys[2] = .init(label: label)
  if modifiedFirst { keys.insert(.init(label: label, modifiers: [.control]), at: 0) }
  try file.setLayoutPlayback(at: address, commandID: id, playback: .init(keys: keys, iterations: 1))
  file = try #require(ConfigurationReader.parse(file.encoded()).file)
  let row = try file.workflow(at: address)
  #expect(row.commands[0].editableKeyboardSequence?.layoutPlayback?.keys == keys)
  #expect(row.executionSupport.isRunnable)
  file.requiresActivationReview = false
  #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false).isEmpty)
  #expect(throws: Writer.SaveError.unsupportedKeyboardShortcut) {
    try file.importOriginalKeyboardTrigger(at: address, layout: layout)
  }
}

@Test func `single layout key and exact identifier require a complete manual plan`() throws {
  let address = EditorFixture.target
  var file = try #require(EditorFixture.snapshot(commands: []).file)
  let key = Command.KeyboardSequence.LayoutPlayback.Key(label: "A", modifiers: [.rightOption])
  try file.setLayoutPlayback(at: address, commandID: nil, playback: .init(keys: [key], iterations: 1))
  #expect(throws: Writer.SaveError.invalidUIElementMatch) {
    try file.setUIElementButton(at: address, commandID: nil, property: .identifier, value: "button")
  }
  try file.setUIElementButton(at: address, commandID: nil, role: .wildcard, property: .identifier, value: " any ")
  let workflow = try file.workflow(at: address)
  let rows = workflow.commands
  #expect(file.requiresActivationReview && workflow.executionSupport.isRunnable)
  #expect(!workflow.hasOnlyRepeatableCommands && !workflow.executionSupport.supportsKeyboardActivation)
  #expect(!workflow.executionSupport.supportsApplicationActivation && !file.canReorderCommands(at: address))
  #expect(!ConfigurationFile.canAppendUIElement(to: rows))
  #expect(rows[1].editableUIElementButton?.value == " any ")
  #expect(throws: Writer.SaveError.unsupportedSentKeystrokes) {
    try file.setLayoutPlayback(at: address, commandID: rows[0].id, playback: .init(keys: [key], iterations: 2))
  }
  #expect(throws: Writer.SaveError.invalidUIElementMatch) {
    try file.setUIElementButton(at: address, commandID: rows[1].id, role: .wildcard, property: .title, value: "New")
  }
  file.requiresActivationReview = false
  let replacement = Command.KeyboardSequence.LayoutPlayback(keys: [.init(label: "B")], iterations: 1)
  try file.setLayoutPlayback(at: address, commandID: rows[0].id, playback: replacement)
  #expect(file.requiresActivationReview)
  for row in rows {
    var copy = file
    try copy.setCommandEnabled(false, commandID: row.id, at: address)
    #expect(try !copy.workflow(at: address).executionSupport.isRunnable)
  }
  try file.editWorkflow(at: address) { $0.execution = "concurrent" }
  #expect(try !file.workflow(at: address).executionSupport.isRunnable)
}

@Test func `layout playback preserves sided modifiers and repetitions through edits and duplication`() async throws {
  typealias Playback = Command.KeyboardSequence.LayoutPlayback
  let original = try snapshot(commands: [playbackRow()], hasActivation: true)
  let playback = Playback(keys: [.init(label: "ö", modifiers: [.rightOption, .shift])], iterations: 3)
  let edit = try await Writer.prepareEdit(in: original) {
    try $0.setLayoutPlayback(at: address, commandID: nil, playback: playback)
    try $0.setLayoutPlayback(at: address, commandID: metadata.id, playback: playback)
    try $0.duplicateCommand(metadata.id, at: address)
  }
  var file = try #require(try ConfigurationReader.parse(edit.document.source).file)
  let rows = try file.workflow(at: address).commands
  #expect(file.requiresActivationReview)
  #expect(rows.count == 3)
  #expect(Set(rows.map(\.id)).count == 3)
  #expect(rows.first?.editableKeyboardSequence?.meta == metadata)
  #expect(rows.allSatisfy { $0.legacyPayload == nil && $0.editableKeyboardSequence?.layoutPlayback == playback })
  #expect(throws: Writer.SaveError.invalidSentKeystrokes) {
    let invalid = Playback(keys: playback.keys, iterations: 33)
    try file.setLayoutPlayback(at: address, commandID: metadata.id, playback: invalid)
  }
  #expect(try file.encoded() == edit.document.source)
}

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
  #expect(added.name == "Send Keystrokes")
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
