import ApplicationCatalog
import Commands
@testable import Configuration
import Foundation
import Testing

private typealias Writer = EditorFixture.Writer
private typealias Workflow = EditorFixture.Workflow
private let target = EditorFixture.target

@Test func `window focus edit changes only the addressed kind and can append`() async throws {
  var workflow = Workflow.nextWindow
  let meta = Command.Metadata(delay: 0.5, id: "row", name: "Custom", isEnabled: false, variableName: "window")
  let command = Command.WindowFocus(kind: .moveFocusToNextWindowGlobal, meta: meta)
  let legacy = try JSONEncoder().encode(["windowFocusCommand": command])
  let row = try ConfigurationDocument.CommandRow(
    id: "row", name: "Original Label", isEnabled: nil, kind: "windowFocusCommand",
    content: .windowFocus(command), legacyPayload: LegacyJSON(#require(String(data: legacy, encoding: .utf8))),
  )
  workflow.commands.insert(row, at: 0)
  let original = try EditorFixture.snapshot(commands: workflow.commands)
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
  #expect(edited.id == row.id && edited.name == row.name && edited.isEnabled == row.isEnabled && edited.kind == row
    .kind)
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
}

@Test func `window focus cannot rewrite unsupported rows or ambiguous IDs`() async throws {
  let unsupported = ConfigurationDocument.CommandRow(
    id: "unknown", name: "Unknown", isEnabled: true, kind: nil, content: .unsupported,
  )
  let known = Workflow.nextWindow.commands[0]
  let original = try EditorFixture.snapshot(commands: [unsupported, known, known])
  for id in [unsupported.id, known.id] {
    await #expect(throws: Writer.SaveError.unsupportedWindowFocus) {
      try await Writer.prepareEdit(in: original) { file in
        try file.setWindowFocus(at: target, commandID: id, kind: .moveFocusToPreviousWindowGlobal)
      }
    }
  }
}

@Test func `changing an assigned window focus action requires review`() async throws {
  let original = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]))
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
    input: "before", mode: .typing, actions: [.insertEnter], meta: .init(delay: 0.5, id: "text", name: "Custom Text"),
  )
  let row = ConfigurationDocument.CommandRow(
    id: "text", name: "Text Row", isEnabled: nil, kind: "textCommand",
    content: .text(.init(kind: .insertText(insertion))), legacyPayload: LegacyJSON(#"{"opaque":true}"#),
  )
  let original = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [row])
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
  #expect(edited.id == row.id && edited.name == row.name && edited.isEnabled == row.isEnabled && edited.kind == row
    .kind)
  #expect(edited.legacyPayload?.source == row.legacyPayload?.source)
  #expect(file.requiresActivationReview)
  await #expect(throws: Writer.SaveError.invalidCommandText) {
    try await Writer.prepareEdit(in: changed.document) {
      try $0.setCommandText(at: target, commandID: row.id, input: String(repeating: "a", count: 257))
    }
  }
}

@Test(arguments: Command.Text.Insertion.Mode.allCases, [false, true])
func `new Insert Text options round trip`(mode: Command.Text.Insertion.Mode, insertsReturn: Bool) async throws {
  let original = try EditorFixture.snapshot()
  let actions: Set<Command.Text.Insertion.Action> = insertsReturn ? [.insertEnter] : []
  let addition = try await Writer.prepareEdit(in: original) {
    try $0.setCommandText(at: target, commandID: nil, input: "line 1\nline 2", mode: mode, actions: actions)
  }
  let file = try #require(addition.document.file)
  let row = try #require(file.workflow(at: target).commands.last)
  guard case let .text(command) = row.content, case let .insertText(insertion) = command.kind else {
    Issue.record("Expected Insert Text")
    return
  }

  #expect(insertion.input == "line 1\nline 2")
  #expect(insertion.mode == mode && insertion.actions == actions)
  #expect(!file.requiresActivationReview)
}

@Test func `changing only the insertion mode validates the saved input against that mode`() async throws {
  let original = try EditorFixture.snapshot()
  let input = String(repeating: "a", count: 257)
  let addition = try await Writer.prepareEdit(in: original) {
    try $0.setCommandText(at: target, commandID: nil, input: input, mode: .paste)
  }
  let id = try #require(addition.document.file?.workflow(at: target).commands.last?.id)
  await #expect(throws: Writer.SaveError.invalidCommandText) {
    try await Writer.prepareEdit(in: addition.document) {
      try $0.setCommandText(at: target, commandID: id, input: input, mode: .typing)
    }
  }
}

@Test func `changing Return alone preserves legacy data and requires activation review`() async throws {
  let insertion = Command.Text.Insertion(
    input: "unchanged", mode: .paste, actions: [.insertEnter],
    meta: .init(delay: 0.5, id: "text", name: "Custom Text", isEnabled: false, notification: .capsule),
  )
  let row = ConfigurationDocument.CommandRow(
    id: "text", name: "Text Row", isEnabled: nil, kind: "textCommand",
    content: .text(.init(kind: .insertText(insertion))),
    legacyPayload: LegacyJSON(#"{"textCommand":{"future":123456789012345678901234567890}}"#),
  )
  let original = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [row])
  let noOp = try await Writer.prepareEdit(in: original) {
    try $0.setCommandText(at: target, commandID: row.id, input: insertion.input, mode: .paste, actions: [.insertEnter])
  }
  #expect(noOp.document.source == original.source)

  let edit = try await Writer.prepareEdit(in: original) {
    try $0.setCommandText(at: target, commandID: row.id, input: insertion.input, mode: .paste, actions: [])
  }
  let file = try #require(edit.document.file)
  let edited = try #require(file.workflow(at: target).commands.first)
  guard case let .text(command) = edited.content, case let .insertText(result) = command.kind else {
    Issue.record("Expected Insert Text")
    return
  }

  #expect(result == .init(input: insertion.input, mode: .paste, meta: insertion.meta))
  #expect(edited.id == row.id && edited.name == row.name && edited.isEnabled == row.isEnabled && edited.kind == row
    .kind)
  #expect(edited.legacyPayload?.source == row.legacyPayload?.source)
  #expect(file.requiresActivationReview)
  #expect(file.keyboardActivations().isEmpty)
}

@Test func `Text can append but rejects invalid input and other command IDs`() async throws {
  let original = try EditorFixture.snapshot()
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
