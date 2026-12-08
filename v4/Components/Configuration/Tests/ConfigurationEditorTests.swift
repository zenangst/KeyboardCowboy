import Commands
@testable import Configuration
import Foundation
import Testing

private typealias Writer = ConfigurationWriter
private typealias Workflow = ConfigurationDocument.Workflow
private typealias Chord = Workflow.KeyboardActivation

private let target = Writer.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "target")
private let app = "com.example.Editor"

@Test func `window focus edit changes only the addressed kind and can append`() async throws {
  var workflow = Workflow.nextWindow
  let meta = Command.Metadata(delay: 0.5, id: "inner", name: "Custom", isEnabled: false, variableName: "window")
  let row = ConfigurationDocument.CommandRow(
    id: "row", name: "Original Label", isEnabled: nil, kind: "windowFocusCommand",
    content: .windowFocus(.init(kind: .moveFocusToNextWindowGlobal, meta: meta)),
    legacyPayload: LegacyJSON(#"{"future":[12345678901234567890123456789]}"#),
  )
  workflow.commands.insert(row, at: 0)
  let original = try snapshot(commands: workflow.commands)
  let edit = try await Writer.prepareEdit(in: original) { file in
    try file.setWindowFocus(at: target, commandID: row.id, kind: .moveFocusToPreviousWindowGlobal)
  }
  let commands = try #require(edit.document.file).workflow(at: target).commands
  let edited = commands[0]
  guard case let .windowFocus(focus) = edited.content else {
    Issue.record("Expected Window Focus")
    return
  }

  #expect(focus.kind == .moveFocusToPreviousWindowGlobal)
  #expect(focus.meta == meta)
  #expect(edited.id == row.id && edited.name == row.name && edited.isEnabled == row.isEnabled && edited.kind == row.kind)
  #expect(edited.legacyPayload?.source == row.legacyPayload?.source)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  #expect(try encoder.encode(commands[1]) == encoder.encode(workflow.commands[1]))

  let appended = try await Writer.prepareEdit(in: edit.document) { file in
    try file.setWindowFocus(at: target, commandID: nil, kind: .moveFocusToNextWindowGlobal)
  }
  let appendedCommands = try #require(appended.document.file).workflow(at: target).commands
  #expect(try encoder.encode(Array(appendedCommands.dropLast())) == encoder.encode(commands))
  #expect(appendedCommands.last?.name == "Next Window")
  await #expect(throws: Writer.SaveError.unsupportedWindowFocus) {
    try await Writer.prepareEdit(in: original) { file in
      try file.setWindowFocus(at: target, commandID: row.id, kind: .moveFocusToNextWindow)
    }
  }
}

@Test func `window focus cannot rewrite unsupported rows or ambiguous IDs`() async throws {
  let unsupported = ConfigurationDocument.CommandRow(
    id: "unknown", name: "Unknown", isEnabled: true, kind: nil, content: .unsupported,
  )
  let known = Workflow.nextWindow.commands[0]
  let original = try snapshot(commands: [unsupported, known, known])
  for id in [unsupported.id, known.id] {
    await #expect(throws: Writer.SaveError.unsupportedWindowFocus) {
      try await Writer.prepareEdit(in: original) { file in
        try file.setWindowFocus(at: target, commandID: id, kind: .moveFocusToPreviousWindowGlobal)
      }
    }
  }
}

@Test func `changing an assigned window focus action requires review`() async throws {
  let original = try snapshot(chord: .init(keyCode: 12, modifiers: [.control]))
  let id = try #require(original.configurations.first?.groups.first?.workflows.first?.commands.first?.id)
  let noOp = try await Writer.prepareEdit(in: original) {
    try $0.setWindowFocus(at: target, commandID: id, kind: .moveFocusToNextWindowGlobal)
  }
  #expect(noOp.document.source == original.source)
  let changed = try await Writer.prepareEdit(in: original) {
    try $0.setWindowFocus(at: target, commandID: id, kind: .moveFocusToPreviousWindowGlobal)
  }
  #expect(changed.document.file?.requiresActivationReview == true)
}

@Test func `changing Text preserves insertion settings and metadata and requires review`() async throws {
  let insertion = Command.Text.Insertion(
    input: "before", mode: .typing, actions: [.insertEnter], meta: .init(delay: 0.5, name: "Custom Text"),
  )
  let row = ConfigurationDocument.CommandRow(
    id: "text", name: "Text Row", isEnabled: nil, kind: "textCommand",
    content: .text(.init(kind: .insertText(insertion))), legacyPayload: LegacyJSON(#"{"opaque":true}"#),
  )
  let original = try snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [row])
  let noOp = try await Writer.prepareEdit(in: original) {
    try $0.setCommandText(at: target, commandID: row.id, input: insertion.input)
  }
  #expect(noOp.document.source == original.source)

  let changed = try await Writer.prepareEdit(in: original) {
    try $0.setCommandText(at: target, commandID: row.id, input: " after\n")
  }
  let file = try #require(changed.document.file)
  let edited = try #require(file.workflow(at: target).commands.first)
  guard case let .text(command) = edited.content, case let .insertText(result) = command.kind else {
    Issue.record("Expected Insert Text")
    return
  }

  #expect(result.input == " after\n")
  #expect(result.mode == insertion.mode && result.actions == insertion.actions && result.meta == insertion.meta)
  #expect(edited.id == row.id && edited.name == row.name && edited.isEnabled == row.isEnabled && edited.kind == row.kind)
  #expect(edited.legacyPayload?.source == row.legacyPayload?.source)
  #expect(file.requiresActivationReview)
  await #expect(throws: Writer.SaveError.invalidCommandText) {
    try await Writer.prepareEdit(in: changed.document) {
      try $0.setCommandText(at: target, commandID: row.id, input: String(repeating: "a", count: 257))
    }
  }
}

@Test func `Text can append but rejects invalid input and other command IDs`() async throws {
  let original = try snapshot()
  let addition = try await Writer.prepareEdit(in: original) {
    try $0.setCommandText(at: target, commandID: nil, input: "example")
  }
  let commands = try #require(addition.document.file).workflow(at: target).commands
  #expect(commands.count == 2)
  #expect(commands.last?.kind == "textCommand")
  guard case let .text(command)? = commands.last?.content, case let .insertText(insertion) = command.kind else {
    Issue.record("Expected a new Insert Text command")
    return
  }

  #expect(insertion.input == "example" && insertion.mode == .instant)
  #expect(addition.document.file?.requiresActivationReview == false)
  for input in ["", "a\0b", String(repeating: "a", count: 16385)] {
    await #expect(throws: Writer.SaveError.invalidCommandText) {
      try await Writer.prepareEdit(in: original) {
        try $0.setCommandText(at: target, commandID: nil, input: input)
      }
    }
  }
  let wrongID = try #require(commands.first?.id)
  await #expect(throws: Writer.SaveError.unsupportedTextCommand) {
    try await Writer.prepareEdit(in: original) {
      try $0.setCommandText(at: target, commandID: wrongID, input: "example")
    }
  }
}

@Test func `workflow enable changes preserve bindings and require review only for explicit activation`() async throws {
  let chord = Chord(keyCode: 12, modifiers: [.control])
  let original = try snapshot(chord: chord)
  let unchanged = try await Writer.prepareEdit(in: original) { try $0.setWorkflowEnabled(true, at: target) }
  #expect(unchanged.document.source == original.source)

  let disabled = try await Writer.prepareEdit(in: original) { try $0.setWorkflowEnabled(false, at: target) }
  let file = try #require(disabled.document.file)
  let workflow = try file.workflow(at: target)
  #expect(!workflow.isEnabled)
  #expect(workflow.keyboardActivation?.keyCode == chord.keyCode)
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.requiresActivationReview)

  let approved = try await Writer.prepareActivationApproval(in: disabled.document)
  let enabled = try await Writer.prepareEdit(in: approved.document) { try $0.setWorkflowEnabled(true, at: target) }
  #expect(enabled.document.file?.requiresActivationReview == true)

  let unbound = try await Writer.prepareEdit(in: snapshot()) { try $0.setWorkflowEnabled(false, at: target) }
  #expect(unbound.document.file?.requiresActivationReview == false)
}

@Test func `clearing a conflicting shortcut requires review and preserves legacy data`() async throws {
  let chord = Chord(keyCode: 12, modifiers: [.control])
  let other = Workflow(id: "other", name: "Other", isEnabled: true, commands: Workflow.nextWindow.commands,
                       keyboardActivation: chord)
  let legacy = LegacyJSON(#"[{"keyCode":42}]"#)
  let original = try await Writer.prepareEdit(in: snapshot(chord: chord, others: [other])) {
    try $0.editWorkflow(at: target) { $0.keyboardShortcuts = legacy }
  }.document
  #expect(original.file?.keyboardActivations().isEmpty == true)
  #expect(original.file?.canClearKeyboardShortcut(at: target) == true)

  let cleared = try await Writer.prepareEdit(in: original) { try $0.clearKeyboardShortcut(at: target) }
  let file = try #require(cleared.document.file)
  let workflow = try file.workflow(at: target)
  #expect(workflow.keyboardActivation == nil)
  #expect(workflow.keyboardShortcuts?.source == legacy.source)
  #expect(file.keyboardActivations().map(\.workflowID) == [other.id])
  #expect(file.requiresActivationReview)

  let mixed = try await Writer.prepareEdit(in: original) {
    try $0.editWorkflow(at: target) {
      $0.keyboardModeActivation = .init(keyCode: 13, modifiers: [.control], modeID: "example")
    }
  }
  await #expect(throws: Writer.SaveError.unsupportedKeyboardShortcut) {
    try await Writer.prepareEdit(in: mixed.document) { try $0.clearKeyboardShortcut(at: target) }
  }
}

@Test func `removing a command only removes the uniquely addressed row`() async throws {
  let first = Workflow.nextWindow.commands[0]
  let second = Workflow.nextWindow.commands[0]
  let original = try snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [first, second])
  let removed = try await Writer.prepareEdit(in: original) { try $0.removeCommand(first.id, at: target) }
  let file = try #require(removed.document.file)
  #expect(try file.workflow(at: target).commands.map(\.id) == [second.id])
  #expect(file.requiresActivationReview)

  let duplicate = try snapshot(commands: [first, first])
  await #expect(throws: Writer.SaveError.commandNotFound) {
    try await Writer.prepareEdit(in: duplicate) { try $0.removeCommand(first.id, at: target) }
  }
}

@Test(arguments: [nil, false, true] as [Bool?])
func `shortcut save preserves scope and consumption and requires review`(consumesInput: Bool?) async throws {
  let original = try snapshot(chord: .init(keyCode: 12, modifiers: [.control, .option], bundleIdentifier: app,
                                           consumesInput: consumesInput))
  let noOp = try await shortcut(original, keyCode: 12, modifiers: [.option, .control])
  #expect(noOp.document.source == original.source)
  #expect(noOp.document.file?.requiresActivationReview == false)

  let edit = try await shortcut(original, keyCode: 13)
  let pending = try #require(edit.document.file)
  let current = try #require(pending.workflow(at: target).keyboardActivation)
  #expect(current.bundleIdentifier == app && current.consumesInput == consumesInput)
  #expect(pending.requiresActivationReview)
  #expect(pending.activationReview().keyboardActivations.map(\.workflowID) == [target.workflowID])

  let approved = try await Writer.prepareActivationApproval(in: edit.document)
  #expect(approved.document.file?.requiresActivationReview == false)
  #expect(approved.document.file?.keyboardActivations().first?.chord.keyCode == 13)
}

@Test func `fresh shortcut requires review and cannot rewrite modes or sequences`() async throws {
  let original = try snapshot()
  let edit = try await shortcut(original, keyCode: 12)
  let pending = try #require(edit.document.file)
  #expect(pending.requiresActivationReview)
  #expect(try pending.workflow(at: target).keyboardActivation?.consumesInput == nil)
  await #expect(throws: Writer.SaveError.invalidKeyboardShortcut) {
    try await shortcut(original, keyCode: 12, modifiers: [.shift])
  }

  let advanced = try await Writer.prepareEdit(in: original) { file in
    try file.editWorkflow(at: target) {
      $0.keyboardModeActivation = .init(keyCode: 12, modifiers: [.control], modeID: "example")
    }
  }
  await #expect(throws: Writer.SaveError.unsupportedKeyboardShortcut) {
    try await shortcut(advanced.document, keyCode: 13)
  }
  let sequence = try await Writer.prepareEdit(in: original) { file in
    try file.editWorkflow(at: target) {
      $0.keyboardSequenceActivation = .init(chords: [.init(keyCode: 12, modifiers: [.control]),
                                                     .init(keyCode: 13, modifiers: [])])
    }
  }
  await #expect(throws: Writer.SaveError.unsupportedKeyboardShortcut) {
    try await shortcut(sequence.document, keyCode: 13)
  }
}

@Test func `shortcut rejects losing or changing other effective routes`() async throws {
  let otherChord = Chord(keyCode: 12, modifiers: [.control])
  let other = Workflow(id: "other", name: "Other", isEnabled: true, commands: Workflow.nextWindow.commands,
                       keyboardActivation: otherChord)
  let duplicate = try snapshot(others: [other])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await shortcut(duplicate, keyCode: 12)
  }

  let scoped = try snapshot(chord: .init(keyCode: 13, modifiers: [.control], bundleIdentifier: app), others: [other])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await shortcut(scoped, keyCode: 12) // Would remove the app from the global route.
  }

  let fn = try snapshot(others: [other])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await shortcut(fn, keyCode: 12, modifiers: [.control, .function]) // Would steal the global route's Fn events.
  }

  var sequence = other
  sequence.keyboardActivation = nil
  sequence.keyboardSequenceActivation = .init(chords: [.init(keyCode: 12, modifiers: [.control]),
                                                       .init(keyCode: 13, modifiers: [])])
  let prefix = try snapshot(others: [sequence])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await shortcut(prefix, keyCode: 12)
  }

  let restoresAnotherRoute = try snapshot(chord: otherChord, others: [other])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await shortcut(restoresAnotherRoute, keyCode: 13)
  }
}

@Test func `editor saves never replace newer bytes or recreate A deleted revision`() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()

  let original = try snapshot()
  try original.source.write(to: location.url)
  let staleChord = try await shortcut(original, keyCode: 12)
  let addition = try await Writer.prepareNextWindowWorkflow(in: original, configurationID: "config", groupID: "group")
  try Writer.save(addition.edit, at: location)
  #expect(throws: Writer.SaveError.conflict) { try Writer.save(staleChord, at: location) }
  #expect(try Data(contentsOf: location.url) == addition.edit.document.source)
  #expect(addition.edit.document.configurations[0].groups[0].workflows.map(\.id) == [target.workflowID, addition.address.workflowID])

  try FileManager.default.removeItem(at: location.url)
  #expect(throws: Writer.SaveError.conflict) { try Writer.save(addition.edit, at: location) }
  #expect(!FileManager.default.fileExists(atPath: location.url.path))
}

@Test func `initial creation is minimal and never overwrites A file that appears`() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let first = try await Writer.prepareNextWindowWorkflow(in: nil, configurationID: "sample", groupID: "sample-group")
  let second = try await Writer.prepareNextWindowWorkflow(in: nil, configurationID: "other-sample", groupID: "other-group")
  #expect(!FileManager.default.fileExists(atPath: location.url.path))

  let appeared = Data("external bytes".utf8)
  try appeared.write(to: location.url)
  #expect(throws: Writer.SaveError.conflict) { try Writer.save(first.edit, at: location) }
  #expect(try Data(contentsOf: location.url) == appeared)
  try FileManager.default.removeItem(at: location.url)

  async let firstSave = save(first.edit, at: location)
  async let secondSave = save(second.edit, at: location)
  let (firstResult, secondResult) = try await (firstSave, secondSave)
  #expect(firstResult != secondResult)
  let document = try ConfigurationReader.load(from: location.url)
  let configuration = try #require(document.configurations.first)
  let group = try #require(configuration.groups.first)
  #expect(document.source == (firstResult ? first.edit.document.source : second.edit.document.source))
  #expect(document.configurations.count == 1 && configuration.groups.count == 1 && group.workflows.count == 1)
  #expect(configuration.id != "sample" && group.id != "sample-group")
  #expect(group.workflows.first?.name == "Next Window" && group.workflows.first?.keyboardActivation == nil)
  #expect(document.file?.activationReview().runnableWorkflows.map(\.name) == ["Next Window"])
}

@Test func `add accepts empty owned configuration and refuses unknown or legacy JSON`() async throws {
  let empty = try ConfigurationReader.parse(Data(#"{"schemaVersion":1,"configurations":[],"requiresActivationReview":false}"#.utf8))
  let addition = try await Writer.prepareNextWindowWorkflow(in: empty, configurationID: nil, groupID: nil)
  let file = try #require(addition.edit.document.file)
  #expect(try file.workflow(at: addition.address).name == "Next Window")
  #expect(!file.requiresActivationReview)

  let noGroups = try ConfigurationReader.parse(ConfigurationFile(configurations: [
    .init(id: "config", name: "Existing Configuration", groups: []),
  ]).encoded())
  let firstGroup = try await Writer.prepareNextWindowWorkflow(in: noGroups, configurationID: "config", groupID: nil)
  #expect(firstGroup.edit.document.configurations.first?.name == "Existing Configuration")
  #expect(firstGroup.edit.document.configurations.first?.groups.first?.workflows.first?.name == "Next Window")

  let unknown = try ConfigurationReader.parse(Data(
    #"{"schemaVersion":1,"configurations":[],"requiresActivationReview":false,"unknown":true}"#.utf8,
  ))
  #expect(!Writer.isEditable(unknown))
  await #expect(throws: Writer.SaveError.unsupportedSource) {
    try await Writer.prepareNextWindowWorkflow(in: unknown, configurationID: nil, groupID: nil)
  }
  let legacy = try ConfigurationReader.parse(Data("[]".utf8))
  await #expect(throws: Writer.SaveError.importRequired) {
    try await Writer.prepareNextWindowWorkflow(in: legacy, configurationID: nil, groupID: nil)
  }
}

private func snapshot(
  chord: Chord? = nil, commands: [ConfigurationDocument.CommandRow] = Workflow.nextWindow.commands, others: [Workflow] = [],
) throws -> ConfigurationDocument {
  let workflow = Workflow(id: target.workflowID, name: "Target", isEnabled: true, commands: commands, keyboardActivation: chord)
  let group = ConfigurationDocument.Group(id: "group", name: "Group", symbol: "folder", color: "#000", isEnabled: true,
                                          workflows: [workflow] + others)
  let file = ConfigurationFile(configurations: [.init(id: "config", name: "Configuration", groups: [group])],
                               requiresActivationReview: false)
  return try ConfigurationReader.parse(file.encoded())
}

private func shortcut(
  _ document: ConfigurationDocument, keyCode: UInt16, modifiers: [Chord.Modifier] = [.control],
) async throws -> Writer.Edit {
  try await Writer.prepareEdit(in: document) {
    try $0.setKeyboardShortcut(at: target, keyCode: keyCode, modifiers: modifiers)
  }
}

@concurrent private func save(_ edit: Writer.Edit, at location: ConfigurationLocation) async throws -> Bool {
  do {
    try Writer.save(edit, at: location)
    return true
  } catch Writer.SaveError.conflict {
    return false
  }
}
