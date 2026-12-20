import ApplicationCatalog
import Commands
@testable import Configuration
import Foundation
import Testing

private typealias Writer = ConfigurationWriter
private typealias Workflow = ConfigurationDocument.Workflow
private typealias Chord = Workflow.KeyboardActivation
private typealias Chain = Workflow.KeyboardSequenceActivation

private let target = Writer.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "target")
private let app = "com.example.Editor"

@Test func `window focus edit changes only the addressed kind and can append`() async throws {
  var workflow = Workflow.nextWindow
  let meta = Command.Metadata(delay: 0.5, id: "row", name: "Custom", isEnabled: false, variableName: "window")
  let command = Command.WindowFocus(kind: .moveFocusToNextWindowGlobal, meta: meta)
  let legacy = try JSONEncoder().encode(["windowFocusCommand": command])
  let row = ConfigurationDocument.CommandRow(
    id: "row", name: "Original Label", isEnabled: nil, kind: "windowFocusCommand",
    content: .windowFocus(command), legacyPayload: LegacyJSON(String(decoding: legacy, as: UTF8.self)),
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
    input: "before", mode: .typing, actions: [.insertEnter], meta: .init(delay: 0.5, id: "text", name: "Custom Text"),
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
  let original = try snapshot()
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
  let original = try snapshot()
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
  let original = try snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [row])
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

@Test func `editing Open preserves settings and legacy bytes and rejects a stale save`() async throws {
  let command = Command.Open(
    application: .init(
      bundleIdentifier: "com.apple.Safari",
      bundleName: "Safari",
      displayName: "Saved Safari",
      path: "/Apps/Safari.app"
    ),
    path: "https://example.com/original",
    reuseBrowserTab: true,
    meta: .init(
      delay: 0.5,
      id: "open",
      name: "Original Open",
      isEnabled: false,
      notification: .capsule,
      variableName: "url"
    ),
  )
  let envelope = try JSONEncoder().encode(["openCommand": command])
  let row = ConfigurationDocument.CommandRow(
    id: "open", name: "Open Row", isEnabled: nil, kind: "openCommand",
    content: .open(command), legacyPayload: LegacyJSON(String(decoding: envelope, as: UTF8.self)),
  )
  let opaque = ConfigurationDocument.CommandRow(
    id: "opaque", name: "Opaque Row", isEnabled: true, kind: "future", content: .unsupported,
    legacyPayload: LegacyJSON(#"{"future":[123456789012345678901234567890]}"#),
  )
  let original = try snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [row, opaque])
  let noOp = try await Writer.prepareEdit(in: original) {
    try $0.setOpenCommand(at: target, commandID: row.id, path: command.path, application: command.application)
  }
  #expect(noOp.document.source == original.source)

  let path = "file:///tmp/a%20file"
  let changed = try await Writer.prepareEdit(in: original) {
    try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: command.application)
  }
  let file = try #require(changed.document.file)
  let commands = try file.workflow(at: target).commands
  let edited = commands[0]
  guard case let .open(result) = edited.content else {
    Issue.record("Expected Open")
    return
  }

  #expect(result.path == path && result.reuseBrowserTab == true && result.meta == command.meta)
  #expect(result.application == command.application && result.application?.displayName == "Saved Safari")
  #expect(edited.id == row.id && edited.name == row.name && edited.isEnabled == row.isEnabled && edited.kind == row
    .kind)
  #expect(edited.legacyPayload?.source == row.legacyPayload?.source)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  #expect(try encoder.encode(commands[1]) == encoder.encode(opaque))
  #expect(file.requiresActivationReview)

  let cleared = try await Writer.prepareEdit(in: changed.document) {
    try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: nil)
  }
  let clearedRow = try #require(cleared.document.file).workflow(at: target).commands[0]
  let clearedCommand = try #require(clearedRow.editableOpenCommand)
  #expect(clearedCommand.application == nil)
  #expect(clearedCommand.reuseBrowserTab == true)
  #expect(clearedRow.legacyPayload?.source == row.legacyPayload?.source)

  let replaced = try await Writer.prepareEdit(in: cleared.document) {
    try $0.setOpenCommand(
      at: target,
      commandID: row.id,
      path: path,
      application: .init(
        bundleIdentifier: "com.example.editor",
        bundleName: "Editor",
        path: "/Editor.app"
      )
    )
  }
  let replacedRow = try #require(replaced.document.file).workflow(at: target).commands[0]
  #expect(replacedRow.editableOpenCommand?.application?.bundleIdentifier == "com.example.editor")
  #expect(replacedRow.editableOpenCommand?.application?.path == "/Editor.app")

  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  try original.source.write(to: location.url)
  try Writer.save(changed, at: location)
  #expect(throws: Writer.SaveError.conflict) { try Writer.save(noOp, at: location) }
  #expect(try Data(contentsOf: location.url) == changed.document.source)
}

@Test func `Open edits reject invalid inputs and lossy legacy envelopes`() async throws {
  let command = Command.Open(path: "https://example.com/", meta: .init(id: "open", name: "Open"))
  let row = ConfigurationDocument.CommandRow(
    id: "open",
    name: "Open",
    isEnabled: true,
    kind: nil,
    content: .open(command)
  )
  let original = try snapshot(commands: [row])
  for path in ["", "relative/path", "file://remote.example/path", "custom:value", "/tmp/a\0b"] {
    await #expect(throws: Writer.SaveError.invalidOpenDestination) {
      try await Writer.prepareEdit(in: original) {
        try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: nil)
      }
    }
  }
  await #expect(throws: Writer.SaveError.invalidOpenApplication) {
    try await Writer.prepareEdit(in: original) {
      try $0.setOpenCommand(
        at: target,
        commandID: row.id,
        path: "/tmp/file",
        application: .init(bundleIdentifier: "com.example.*", bundleName: "App", path: "/App.app")
      )
    }
  }

  var lossy = row
  lossy.legacyPayload = LegacyJSON(#"""
  {"openCommand":{"path":"https://example.com/","meta":{"id":"open","name":"Open","enabled":true,\#
  "notification":"future"}}}
  """#)
  #expect(lossy.editableOpenCommand == nil)
  for commands in [[lossy], [row, row], Workflow.nextWindow.commands] {
    let readOnly = try snapshot(commands: commands)
    await #expect(throws: Writer.SaveError.unsupportedOpenCommand) {
      try await Writer.prepareEdit(in: readOnly) {
        try $0.setOpenCommand(at: target, commandID: row.id, path: "/tmp/file", application: nil)
      }
    }
  }
}

@Test(arguments: ["before", "later", "disabled", "metadataDisabled", "invalid", "self"])
func `Open destinations use only earlier valid output producers`(producer: String) async throws {
  let command = Command.Open(path: "/tmp/original", meta: .init(id: "open", name: "Open", variableName: "result"))
  let row = ConfigurationDocument.CommandRow(
    id: "open",
    name: "Open",
    isEnabled: true,
    kind: "openCommand",
    content: .open(command)
  )
  let shortcut = Command.Shortcut(
    shortcutIdentifier: producer == "invalid" ? "" : "00000000-0000-0000-0000-000000000000",
    meta: .init(id: "shortcut", isEnabled: producer != "metadataDisabled", variableName: "result"),
  )
  let source = ConfigurationDocument.CommandRow(
    id: "shortcut", name: "Shortcut", isEnabled: producer != "disabled", kind: "runShortcut",
    content: .shortcut(shortcut),
  )
  let commands = switch producer {
  case "later": [row, source]
  case "self": [row]
  default: [source, row]
  }
  let original = try snapshot(commands: commands)
  let path = "$result/file"
  if producer == "before" {
    let edit = try await Writer.prepareEdit(in: original) {
      try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: nil)
    }
    let file = try #require(edit.document.file)
    #expect(file.editableOpenCommand(at: target, commandID: row.id)?.path == path)
    #expect(file.activationReview().runnableWorkflows.map(\.id) == [target.workflowID])
    let noOp = try await Writer.prepareEdit(in: edit.document) {
      try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: nil)
    }
    #expect(noOp.document.source == edit.document.source)
  } else {
    await #expect(throws: Writer.SaveError.invalidOpenDestination) {
      try await Writer.prepareEdit(in: original) {
        try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: nil)
      }
    }
  }
}

@Test func `Safari reuse changes only for an explicit Safari web destination`() async throws {
  let safari = ApplicationCatalog.Application(
    bundleIdentifier: "com.apple.Safari",
    bundleName: "Safari",
    path: "/Safari.app"
  )
  let path = "https://example.com/?literal=$dollar"
  let command = Command.Open(application: safari, path: path, meta: .init(id: "open", name: "Open"))
  let row = ConfigurationDocument.CommandRow(
    id: "open",
    name: "Open",
    isEnabled: true,
    kind: "openCommand",
    content: .open(command)
  )
  let original = try snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [row])
  let optedIn = try await Writer.prepareEdit(in: original) {
    try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: safari, reuseBrowserTab: true)
  }
  let file = try #require(optedIn.document.file)
  #expect(file.requiresActivationReview)
  #expect(file.editableOpenCommand(at: target, commandID: row.id)?.reuseBrowserTab == true)

  let ineligible: [(String, ApplicationCatalog.Application?)] = [
    ("$PASTEBOARD", safari),
    ("/tmp/a", safari),
    (path, nil)
  ]
  for (path, application) in ineligible {
    let edit = try await Writer.prepareEdit(in: optedIn.document) {
      try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: application, reuseBrowserTab: false)
    }
    let edited = edit.document.file?.editableOpenCommand(at: target, commandID: row.id)
    #expect(edited?.reuseBrowserTab == true)
    #expect(edited?.path == path && edited?.application == application)
  }
  let optedOut = try await Writer.prepareEdit(in: optedIn.document) {
    try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: safari, reuseBrowserTab: false)
  }
  #expect(optedOut.document.file?.editableOpenCommand(at: target, commandID: row.id)?.reuseBrowserTab == false)
}

@Test(arguments: [nil, "inputSourceCommand", "inputSource"] as [String?])
func `input source edit preserves an unavailable saved ID until explicitly replaced`(kind: String?) async throws {
  let missingID = "com.example.Missing:en-US"
  let newID = "com.example.Layout:fr"
  let meta = Command.Metadata(delay: 0.5, id: "source", name: "Custom Source", isEnabled: false, variableName: "source")
  let row = ConfigurationDocument.CommandRow(
    id: "source", name: "Source Row", isEnabled: nil, kind: kind,
    content: .inputSource(.init(inputSourceID: missingID, meta: meta)),
    legacyPayload: LegacyJSON(#"{"opaque":[42]}"#),
  )
  let chord = Chord(keyCode: 12, modifiers: [.control], bundleIdentifier: app, consumesInput: false)
  let neighbor = Workflow.nextWindow.commands[0]
  let original = try snapshot(chord: chord, commands: [row, neighbor])
  let noOp = try await Writer.prepareEdit(in: original) {
    try $0.setInputSource(at: target, commandID: row.id, inputSourceID: missingID)
  }
  #expect(noOp.document.source == original.source)
  #expect(noOp.document.file?.requiresActivationReview == false)

  let changed = try await Writer.prepareEdit(in: original) {
    try $0.setInputSource(at: target, commandID: row.id, inputSourceID: newID)
  }
  let file = try #require(changed.document.file)
  let workflow = try file.workflow(at: target)
  let edited = try #require(workflow.commands.first)
  guard case let .inputSource(command) = edited.content else {
    Issue.record("Expected an Input Source command")
    return
  }

  #expect(command.inputSourceID == newID && command.meta == meta)
  #expect(edited.id == row.id && edited.name == row.name && edited.isEnabled == row.isEnabled && edited.kind == row
    .kind)
  #expect(edited.legacyPayload?.source == row.legacyPayload?.source)
  #expect(workflow.commands.map(\.id) == [row.id, neighbor.id])
  let activation = try #require(workflow.keyboardActivation)
  #expect(activation.keyCode == chord.keyCode && activation.modifiers == chord.modifiers)
  #expect(activation.bundleIdentifier == chord.bundleIdentifier && activation.consumesInput == chord.consumesInput)
  #expect(file.requiresActivationReview)
}

@Test func `input source can append but rejects invalid IDs and unsupported rows`() async throws {
  let original = try snapshot()
  let sourceID = "com.example.Layout:fr"
  let addition = try await Writer.prepareEdit(in: original) {
    try $0.setInputSource(at: target, commandID: nil, inputSourceID: sourceID)
  }
  let file = try #require(addition.document.file)
  let rows = try file.workflow(at: target).commands
  #expect(rows.count == 2)
  let row = try #require(rows.last)
  guard case let .inputSource(command) = row.content else {
    Issue.record("Expected a new Input Source command")
    return
  }

  #expect(row.kind == "inputSourceCommand" && row.id == command.meta.id && row.isEnabled == true)
  #expect(command.inputSourceID == sourceID)
  #expect(!file.requiresActivationReview)
  for invalid in ["", "a\0b"] {
    await #expect(throws: Writer.SaveError.invalidInputSource) {
      try await Writer.prepareEdit(in: original) {
        try $0.setInputSource(at: target, commandID: nil, inputSourceID: invalid)
      }
    }
  }

  let other = try #require(rows.first)
  let duplicates = try snapshot(commands: [other, row, row])
  await #expect(throws: Writer.SaveError.unsupportedInputSourceCommand) {
    try await Writer.prepareEdit(in: duplicates) {
      try $0.setInputSource(at: target, commandID: other.id, inputSourceID: sourceID)
    }
  }
  await #expect(throws: Writer.SaveError.commandNotFound) {
    try await Writer.prepareEdit(in: duplicates) {
      try $0.setInputSource(at: target, commandID: row.id, inputSourceID: sourceID)
    }
  }
}

@Test func `retargeting a workflow call preserves row metadata and unsupported payloads`() async throws {
  let meta = Command.Metadata(delay: 0.5, id: "call", name: "Custom Call", isEnabled: false, variableName: "result")
  let row = ConfigurationDocument.CommandRow(
    id: "call", name: "Call Row", isEnabled: nil, kind: "runWorkflow",
    content: .runWorkflow(.init(workflowID: "first", meta: meta)), legacyPayload: LegacyJSON(#"{"call":true}"#),
  )
  let unsupported = ConfigurationDocument.CommandRow(
    id: "opaque", name: "Unsupported", isEnabled: true, kind: "futureCommand",
    content: .unsupported, legacyPayload: LegacyJSON(#"{"future":[1,2,3]}"#),
  )
  let candidates = ["first", "second"].map { Workflow(id: $0, name: "Same Name", isEnabled: true, commands: []) }
  let original = try snapshot(
    chord: .init(keyCode: 12, modifiers: [.control]),
    commands: [row, unsupported],
    others: candidates
  )
  let noOp = try await Writer.prepareEdit(in: original) {
    try $0.setWorkflowCall(at: target, commandID: row.id, workflowID: "first")
  }
  #expect(noOp.document.source == original.source)

  let edit = try await Writer.prepareEdit(in: original) {
    try $0.setWorkflowCall(at: target, commandID: row.id, workflowID: "second")
  }
  let file = try #require(edit.document.file)
  let commands = try file.workflow(at: target).commands
  let edited = try #require(commands.first)
  guard case let .runWorkflow(call) = edited.content else {
    Issue.record("Expected Run Workflow")
    return
  }

  #expect(call.workflowID == "second")
  #expect(call.meta == meta)
  #expect(edited.id == row.id && edited.name == row.name && edited.isEnabled == row.isEnabled && edited.kind == row
    .kind)
  #expect(edited.legacyPayload?.source == row.legacyPayload?.source)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  #expect(try encoder.encode(commands.last) == encoder.encode(unsupported))
  #expect(file.requiresActivationReview)
}

@Test func `workflow call targets use saved IDs and context and reject missing and ambiguous targets`() throws {
  let valid = Workflow(id: "valid", name: "Same Name", isEnabled: true, commands: [])
  let duplicate = Workflow(id: "duplicate", name: "Same Name", isEnabled: true, commands: [])
  let emptyID = Workflow(id: "", name: "Same Name", isEnabled: true, commands: [])
  let other = Workflow(id: "other", name: "Same Name", isEnabled: true, commands: [])
  let call = workflowCall(to: "missing")
  let document = try snapshot(commands: [call], others: [valid, duplicate, emptyID])
  var file = try #require(document.file)
  file.configurations.append(.init(id: "other", name: "Other Configuration", groups: [
    .init(id: "group", name: "Other Group", symbol: "", color: "", isEnabled: false, workflows: [duplicate, other]),
  ]))

  let options = file.workflowCallTargets(excluding: target.workflowID)
  #expect(options.map(\.id) == ["valid", "other"])
  #expect(options.map(\.name) == ["Same Name", "Same Name"])
  #expect(options.map(\.configurationName) == ["Configuration", "Other Configuration"])
  #expect(options.map(\.groupName) == ["Group", "Other Group"])
  for id in ["missing", "duplicate", ""] {
    #expect(throws: Writer.SaveError.invalidWorkflowCallTarget) {
      try file.setWorkflowCall(at: target, commandID: call.id, workflowID: id)
    }
  }

  for rows in [[workflowCall(to: "missing", kind: "builtInCommand")], [call, call]] {
    try file.editWorkflow(at: target) { $0.commands = rows }
    #expect(throws: Writer.SaveError.unsupportedWorkflowCall) {
      try file.setWorkflowCall(at: target, commandID: call.id, workflowID: valid.id)
    }
  }
}

@Test(arguments: ["target", "direct", "indirect", "loop"])
func `retargeting rejects cycles even through disabled calls`(candidate: String) throws {
  let call = workflowCall(to: "valid")
  let direct = Workflow(id: "direct", name: "Direct", isEnabled: true, commands: [workflowCall(to: target.workflowID)])
  let indirect = Workflow(id: "indirect", name: "Indirect", isEnabled: true, commands: [workflowCall(to: direct.id)])
  let loop = Workflow(id: "loop", name: "Loop", isEnabled: true, commands: [workflowCall(to: "loop")])
  let document = try snapshot(commands: [call], others: [direct, indirect, loop])
  var file = try #require(document.file)
  #expect(throws: Writer.SaveError.workflowCallCycle) {
    try file.setWorkflowCall(at: target, commandID: call.id, workflowID: candidate)
  }
  #expect(try file.encoded() == document.source)
}

@Test(arguments: [true, false])
func `creating Run Workflow appends an exact saved target and stays manual only`(hasShortcut: Bool) async throws {
  let unselected = Workflow(id: "first", name: "Same Name", isEnabled: false, commands: Workflow.nextWindow.commands)
  let selected = Workflow(id: "second", name: "Same Name", isEnabled: true, commands: Workflow.nextWindow.commands)
  let chord = hasShortcut ? Chord(keyCode: 12, modifiers: [.control]) : nil
  let originalCommands = Workflow.nextWindow.commands
  let original = try snapshot(chord: chord, commands: originalCommands, others: [unselected, selected])
  #expect(original.file?.keyboardActivations().map(\.workflowID) == (hasShortcut ? [target.workflowID] : []))
  let edit = try await Writer.prepareEdit(in: original) {
    try $0.setWorkflowCall(at: target, commandID: nil, workflowID: selected.id)
  }
  let file = try #require(edit.document.file)
  let workflow = try file.workflow(at: target)
  let row = try #require(workflow.commands.last)
  guard case let .runWorkflow(call) = row.content else {
    Issue.record("Expected an appended Run Workflow command")
    return
  }

  #expect(workflow.commands.dropLast().map(\.id) == originalCommands.map(\.id))
  #expect(row.kind == "runWorkflow" && row.name == "Run Workflow" && row.isEnabled == true)
  #expect(row.id == call.meta.id && call.meta.isEnabled)
  #expect(!workflow.commands.dropLast().contains { $0.id == row.id })
  #expect(call.workflowID == selected.id)
  #expect(workflow.keyboardActivation?.keyCode == chord?.keyCode)
  #expect(file.requiresActivationReview == hasShortcut)
  #expect(file.activationReview().runnableWorkflows.map(\.id) == [target.workflowID, selected.id])
  #expect(file.keyboardActivations().isEmpty)
}

@Test func `creating Run Workflow rejects invalid targets without changing the snapshot`() throws {
  let duplicate = Workflow(id: "duplicate", name: "Duplicate", isEnabled: true, commands: [])
  let direct = Workflow(id: "direct", name: "Direct", isEnabled: true, commands: [workflowCall(to: target.workflowID)])
  let indirect = Workflow(id: "indirect", name: "Indirect", isEnabled: true, commands: [workflowCall(to: direct.id)])
  let original = try snapshot(others: [duplicate, duplicate, direct, indirect])
  var file = try #require(original.file)
  for id in ["", "missing", duplicate.id] {
    #expect(throws: Writer.SaveError.invalidWorkflowCallTarget) {
      try file.setWorkflowCall(at: target, commandID: nil, workflowID: id)
    }
  }
  for id in [target.workflowID, indirect.id] {
    #expect(throws: Writer.SaveError.workflowCallCycle) {
      try file.setWorkflowCall(at: target, commandID: nil, workflowID: id)
    }
  }
  #expect(try file.encoded() == original.source)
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
  let other = Workflow(
    id: "other",
    name: "Other",
    isEnabled: true,
    commands: Workflow.nextWindow.commands,
    keyboardActivation: chord
  )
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

@Test func `moving a command swaps adjacent rows without rewriting their contents`() async throws {
  let focus = ConfigurationDocument.CommandRow(
    id: "focus", name: "Custom Window", isEnabled: nil, kind: "windowFocusCommand",
    content: .windowFocus(.init(
      kind: .moveFocusToPreviousWindowGlobal,
      meta: .init(delay: 0.5, id: "focus", name: "Previous", variableName: "window"),
    )),
  )
  let opaque = ConfigurationDocument.CommandRow(
    id: "opaque", name: "Unknown", isEnabled: false, kind: "futureCommand", content: .unsupported,
    legacyPayload: LegacyJSON(#"{"future":[12345678901234567890123456789]}"#),
  )
  let rows = [focus, opaque, Workflow.nextWindow.commands[0]]
  let original = try snapshot(commands: rows)
  let moved = try await Writer.prepareEdit(in: original) {
    try $0.moveCommand(opaque.id, direction: .up, at: target)
  }
  let file = try #require(moved.document.file)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  #expect(try encoder.encode(file.workflow(at: target).commands) == encoder.encode([opaque, focus, rows[2]]))
  #expect(!file.requiresActivationReview)

  let restored = try await Writer.prepareEdit(in: moved.document) {
    try $0.moveCommand(opaque.id, direction: .down, at: target)
  }
  #expect(restored.document.source == original.source)
}

@Test func `command move rejects missing or ambiguous row and workflow identities`() async throws {
  let row = Workflow.nextWindow.commands[0]
  let other = Workflow.nextWindow.commands[0]
  let empty = ConfigurationDocument.CommandRow(
    id: "", name: "Unknown", isEnabled: false, kind: nil, content: .unsupported,
  )
  for rows in [[row, other, other], [row, empty]] {
    let document = try snapshot(commands: rows)
    #expect(document.file?.canReorderCommands(at: target) == false)
    await #expect(throws: Writer.SaveError.commandNotFound) {
      try await Writer.prepareEdit(in: document) { try $0.moveCommand(row.id, direction: .down, at: target) }
    }
  }
  let original = try snapshot(commands: [row, other])
  #expect(original.file?.canReorderCommands(at: target) == true)
  await #expect(throws: Writer.SaveError.commandNotFound) {
    try await Writer.prepareEdit(in: original) { try $0.moveCommand("missing", direction: .down, at: target) }
  }

  let duplicate = Workflow(id: target.workflowID, name: "Duplicate", isEnabled: true, commands: [row, other])
  let ambiguous = try snapshot(commands: [row, other], others: [duplicate])
  #expect(ambiguous.file?.canReorderCommands(at: target) == false)
  await #expect(throws: Writer.SaveError.workflowNotFound) {
    try await Writer.prepareEdit(in: ambiguous) { try $0.moveCommand(row.id, direction: .down, at: target) }
  }
}

@Test func `command boundary moves keep approval but changed order requires fresh approval`() async throws {
  let first = Workflow.nextWindow.commands[0]
  let second = ConfigurationDocument.CommandRow(
    id: "previous", name: "Previous Window", isEnabled: true, kind: "windowFocusCommand",
    content: .windowFocus(.init(
      kind: .moveFocusToPreviousWindowGlobal, meta: .init(id: "previous", name: "Previous Window"),
    )),
  )
  let original = try snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [first, second])
  let boundary = try await Writer.prepareEdit(in: original) {
    try $0.moveCommand(first.id, direction: .up, at: target)
    try $0.moveCommand(second.id, direction: .down, at: target)
  }
  #expect(boundary.document.source == original.source)

  let moved = try await Writer.prepareEdit(in: original) { try $0.moveCommand(first.id, direction: .down, at: target) }
  let approved = try await Writer.prepareActivationApproval(in: moved.document)
  let movedAgain = try await Writer.prepareEdit(in: moved.document) {
    try $0.moveCommand(first.id, direction: .up, at: target)
  }
  #expect(moved.document.file?.requiresActivationReview == true)
  #expect(moved.document.file?.activationReview().keyboardActivations.map(\.workflowID) == [target.workflowID])
  #expect(movedAgain.document.file?.requiresActivationReview == true)

  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  try original.source.write(to: location.url)
  try Writer.save(moved, at: location)
  try Writer.save(movedAgain, at: location)
  #expect(throws: Writer.SaveError.conflict) { try Writer.save(approved, at: location) }
  #expect(try Data(contentsOf: location.url) == movedAgain.document.source)
}

@Test func `duplicating preserves typed commands while leaving the copy unbound`() async throws {
  let focus = Workflow.nextWindow.commands[0]
  let meta = Command.Metadata(
    delay: 0.5,
    id: "row",
    name: "Insertion",
    isEnabled: false,
    notification: .bezel,
    variableName: "result"
  )
  let text = ConfigurationDocument.CommandRow(
    id: "row", name: "Insert text", isEnabled: nil, kind: "textCommand",
    content: .text(.init(kind: .insertText(.init(input: "a\nb", mode: .typing, actions: [.insertEnter], meta: meta)))),
  )
  let call = ConfigurationDocument.CommandRow(
    id: "call", name: "Call workflow", isEnabled: false, kind: nil,
    content: .runWorkflow(.init(workflowID: "other", meta: .init(id: "call"))),
  )
  let other = Workflow(id: "other", name: "Other", isEnabled: true, commands: Workflow.nextWindow.commands)
  let original = try await Writer.prepareEdit(in: snapshot(commands: [focus, text, call], others: [other])) {
    try $0.editWorkflow(at: target) {
      $0.isEnabled = false
      $0.execution = "serial"
      $0.keyboardActivation = .init(keyCode: 12, modifiers: [.control], bundleIdentifier: app)
      $0.keyboardModeActivation = .init(keyCode: 13, modifiers: [.control], modeID: "example")
      $0.keyboardSequenceActivation = .init(chords: [
        .init(keyCode: 12, modifiers: [.control]),
        .init(keyCode: 13, modifiers: [])
      ])
      $0.applicationActivationBundleID = app
      $0.trigger = LegacyJSON(#"{"application":{"bundleIdentifier":"com.example.Editor"}}"#)
      $0.keyboardShortcuts = LegacyJSON(#"[{"keyCode":42}]"#)
    }
  }.document
  let copyID = UUID().uuidString
  let edit = try await Writer.prepareEdit(in: original) { try $0.duplicateWorkflow(at: target, withID: copyID) }

  let file = try #require(edit.document.file)
  let workflows = file.configurations[0].groups[0].workflows
  #expect(workflows.map(\.id) == [target.workflowID, other.id, copyID])
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  #expect(try encoder.encode(Array(workflows.dropLast())) == encoder
    .encode(original.configurations[0].groups[0].workflows))
  #expect(!file.requiresActivationReview)
  let copy = try #require(workflows.last)
  #expect(copy.name == "Target Copy" && !copy.isEnabled && copy.execution == "serial")
  #expect(copy.keyboardActivation == nil && copy.keyboardModeActivation == nil && copy
    .keyboardSequenceActivation == nil)
  #expect(copy.applicationActivationBundleID == nil && copy.trigger == nil && copy.keyboardShortcuts == nil)
  #expect(copy.commands.map(\.name) == [focus.name, text.name, call.name])
  #expect(copy.commands.map(\.isEnabled) == [focus.isEnabled, text.isEnabled, call.isEnabled])
  #expect(copy.commands.map(\.kind) == [focus.kind, text.kind, call.kind])
  #expect(Set(copy.commands.map(\.id)).count == 3)
  #expect(Set(copy.commands.map(\.id)).isDisjoint(with: [focus.id, text.id, call.id, meta.id]))
  guard case let .windowFocus(copiedFocus) = copy.commands[0].content,
        case let .text(copiedText) = copy.commands[1].content, case let .insertText(insertion) = copiedText.kind,
        case let .runWorkflow(copiedCall) = copy.commands[2].content
  else {
    Issue.record("Expected the same typed commands in order")
    return
  }

  #expect(copiedFocus.kind == .moveFocusToNextWindowGlobal && copiedFocus.meta.id == copy.commands[0].id)
  #expect(insertion.meta.id != meta.id && insertion.meta.id == copy.commands[1].id)
  var restored = insertion.meta
  restored.id = meta.id
  #expect(restored == meta)
  #expect(insertion.input == "a\nb" && insertion.mode == .typing && insertion.actions == [.insertEnter])
  #expect(copiedCall.workflowID == other.id && copiedCall.meta.id == copy.commands[2].id)
}

@Test func `duplicating rejects opaque and unsupported data even in disabled commands`() throws {
  let focus = Workflow.nextWindow.commands[0]
  let opaque = LegacyJSON(#"{"meta":{"id":"old"},"future":true}"#)
  let blocked: [(ConfigurationDocument.CommandRow.Content, LegacyJSON?)] = [
    (.unsupported, nil),
    (.invalid("unrecognized"), nil),
    (.runWorkflow(.init(workflowID: target.workflowID)), nil),
    (focus.content, opaque),
  ]
  for (content, payload) in blocked {
    let row = ConfigurationDocument.CommandRow(
      id: "blocked", name: "Blocked", isEnabled: false, kind: nil, content: content, legacyPayload: payload,
    )
    let original = try snapshot(commands: [focus, row])
    var file = try #require(original.file)
    #expect(throws: Writer.SaveError.unsupportedWorkflowDuplication) {
      try file.duplicateWorkflow(at: target, withID: "copy")
    }
    #expect(try file.encoded() == original.source)
  }

  var file = try #require(snapshot().file)
  try file.editWorkflow(at: target) { $0.metadata = opaque }
  #expect(throws: Writer.SaveError.unsupportedWorkflowDuplication) {
    try file.duplicateWorkflow(at: target, withID: "copy")
  }
  try file.editWorkflow(at: target) {
    $0.metadata = nil
    $0.legacyFields = ["future": opaque]
  }
  #expect(throws: Writer.SaveError.unsupportedWorkflowDuplication) {
    try file.duplicateWorkflow(at: target, withID: "copy")
  }
}

@Test func `duplicating refuses ambiguous workflow addresses`() throws {
  let duplicate = Workflow(id: target.workflowID, name: "Other", isEnabled: true, commands: [])
  var file = try #require(snapshot(others: [duplicate]).file)
  #expect(throws: Writer.SaveError.workflowNotFound) {
    try file.duplicateWorkflow(at: target, withID: "copy")
  }
}

@Test(arguments: [false, true])
func `deleting a workflow preserves the other rows and reviews removed activation`(hasActivation: Bool) async throws {
  let chord = Chord(keyCode: 12, modifiers: [.control])
  let other = Workflow(
    id: "other",
    name: "Other",
    isEnabled: true,
    commands: Workflow.nextWindow.commands,
    keyboardActivation: chord
  )
  let original = try snapshot(chord: hasActivation ? chord : nil, others: [other])
  let deletion = try await Writer.prepareEdit(in: original) { try $0.removeWorkflow(at: target) }
  let file = try #require(deletion.document.file)
  #expect(file.configurations.map(\.id) == [target.configurationID])
  let configuration = try #require(file.configurations.first)
  #expect(configuration.groups.map(\.id) == [target.groupID])
  let remaining = try #require(configuration.groups.first).workflows
  #expect(remaining.map(\.id) == [other.id])
  #expect(remaining.first?.commands.map(\.id) == other.commands.map(\.id))
  #expect(file.requiresActivationReview == hasActivation)
  if hasActivation {
    #expect(original.file?.keyboardActivations().isEmpty == true)
    #expect(file.activationReview().keyboardActivations.map(\.workflowID) == [other.id])
  }
}

@Test func `workflow deletion refuses callers in disabled groups and newer revisions with callers`() async throws {
  let row = ConfigurationDocument.CommandRow(
    id: "call", name: "Run Target", isEnabled: false, kind: nil,
    content: .runWorkflow(.init(workflowID: target.workflowID)),
  )
  let caller = Workflow(id: "caller", name: "Caller", isEnabled: false, commands: [row])
  let group = ConfigurationDocument.Group(
    id: "other-group", name: "Disabled Group", symbol: "folder", color: "#000", isEnabled: false, workflows: [caller],
  )
  let original = try snapshot()
  let deletion = try await Writer.prepareEdit(in: original) { try $0.removeWorkflow(at: target) }
  let addition = try await Writer.prepareEdit(in: original) {
    $0.configurations.append(.init(id: "other-config", name: "Other Configuration", groups: [group]))
  }
  let callerNames = ["Other Configuration › Disabled Group › Caller (caller)"]
  #expect(addition.document.file?.workflowCallers(of: target.workflowID) == callerNames)
  await #expect(throws: Writer.SaveError.workflowReferenced(callerNames)) {
    try await Writer.prepareEdit(in: addition.document) { try $0.removeWorkflow(at: target) }
  }

  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  try original.source.write(to: location.url)
  try Writer.save(addition, at: location)
  #expect(throws: Writer.SaveError.conflict) { try Writer.save(deletion, at: location) }
  #expect(try Data(contentsOf: location.url) == addition.document.source)
}

@Test(arguments: [nil, false, true] as [Bool?])
func `shortcut save preserves scope and consumption and requires review`(consumesInput: Bool?) async throws {
  let original = try snapshot(chord: .init(
    keyCode: 12,
    modifiers: [.control, .option],
    bundleIdentifier: app,
    consumesInput: consumesInput
  ))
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
      $0.keyboardSequenceActivation = .init(chords: [
        .init(keyCode: 12, modifiers: [.control]),
        .init(keyCode: 13, modifiers: [])
      ])
    }
  }
  await #expect(throws: Writer.SaveError.unsupportedKeyboardShortcut) {
    try await shortcut(sequence.document, keyCode: 13)
  }
}

@Test func `shortcut rejects losing or changing other effective routes`() async throws {
  let otherChord = Chord(keyCode: 12, modifiers: [.control])
  let other = Workflow(
    id: "other",
    name: "Other",
    isEnabled: true,
    commands: Workflow.nextWindow.commands,
    keyboardActivation: otherChord
  )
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
  sequence.keyboardSequenceActivation = .init(chords: [
    .init(keyCode: 12, modifiers: [.control]),
    .init(keyCode: 13, modifiers: [])
  ])
  let prefix = try snapshot(others: [sequence])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await shortcut(prefix, keyCode: 12)
  }

  let restoresAnotherRoute = try snapshot(chord: otherChord, others: [other])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await shortcut(restoresAnotherRoute, keyCode: 13)
  }
}

@Test func `chord chain saves round trip and require review for add edit and removal`() async throws {
  let original = try snapshot()
  let chords: [Chain.Chord] = [
    .init(keyCode: 12, modifiers: [.control, .option]), .init(keyCode: 13, modifiers: []),
    .init(keyCode: 14, modifiers: [.shift]),
  ]
  let added = try await chain(original, .init(chords: chords))
  let pending = try #require(added.document.file)
  let reviewed = try #require(pending.activationReview().keyboardSequenceActivations.first)
  #expect(reviewed.workflowID == target.workflowID)
  #expect(reviewed.sequence.chords.map(\.keyCode) == [12, 13, 14])
  #expect(reviewed.sequence.leaderKey == nil && reviewed.sequence.bundleIdentifier == nil)
  #expect(pending.requiresActivationReview)
  #expect(try pending.workflow(at: target).keyboardActivation == nil)

  let approved = try await Writer.prepareActivationApproval(in: added.document)
  let reorderedModifiers = [Chain.Chord(keyCode: 12, modifiers: [.option, .control])] + chords.dropFirst()
  let noOp = try await chain(approved.document, .init(chords: reorderedModifiers, leaderKey: false))
  #expect(noOp.document.source == approved.document.source)
  #expect(noOp.document.file?.requiresActivationReview == false)

  let leader = try await chain(approved.document, .init(chords: chords, bundleIdentifier: app, leaderKey: true))
  let leaderFile = try #require(leader.document.file)
  #expect(leaderFile.requiresActivationReview)
  #expect(leaderFile.keyboardSequenceActivations().first?.sequence.leaderKey == true)
  #expect(leaderFile.keyboardSequenceActivations().first?.sequence.bundleIdentifier == app)

  let approvedLeader = try await Writer.prepareActivationApproval(in: leader.document)
  let cleared = try await Writer.prepareEdit(in: approvedLeader.document) { try $0.clearKeyboardSequence(at: target) }
  let clearedFile = try #require(cleared.document.file)
  #expect(clearedFile.requiresActivationReview)
  #expect(try clearedFile.workflow(at: target).keyboardSequenceActivation == nil)
}

@Test func `chord chain rejects invalid shape and suppression without exact scope`() async throws {
  let original = try snapshot()
  let prefix = Chain.Chord(keyCode: 12, modifiers: [.control])
  let suffix = Chain.Chord(keyCode: 13, modifiers: [])
  let valid = [prefix, suffix]
  let invalid: [Chain] = [
    .init(chords: [prefix]),
    .init(chords: [prefix] + Array(repeating: suffix, count: 32)),
    .init(chords: [.init(keyCode: 12, modifiers: [.shift]), suffix]),
    .init(chords: [prefix, .init(keyCode: 13, modifiers: [.shift, .shift])]),
    .init(chords: [prefix, .init(keyCode: 128, modifiers: [])]),
    .init(chords: valid, bundleIdentifier: "com.example.*", leaderKey: true),
    .init(chords: valid, leaderKey: true),
  ]
  for sequence in invalid {
    await #expect(throws: Writer.SaveError.invalidKeyboardSequence) {
      try await chain(original, sequence)
    }
  }
  let longest = try await chain(original, .init(chords: [prefix] + Array(repeating: suffix, count: 31)))
  #expect(longest.document.file?.keyboardSequenceActivations().first?.sequence.chords.count == 32)
}

@Test func `chord chain cannot replace single or mode shortcuts or use manual only commands`() async throws {
  let sequence = Chain(chords: [.init(keyCode: 12, modifiers: [.control]), .init(keyCode: 13, modifiers: [])])
  let single = try snapshot(chord: .init(keyCode: 12, modifiers: [.control]))
  let mode = try await Writer.prepareEdit(in: snapshot()) {
    try $0.editWorkflow(at: target) {
      $0.keyboardModeActivation = .init(keyCode: 12, modifiers: [.control], modeID: "example")
    }
  }
  let manual = try await Writer.prepareEdit(in: snapshot()) {
    try $0.setCommandText(at: target, commandID: nil, input: "text")
  }
  for document in [single, mode.document, manual.document] {
    #expect(document.file?.canClearKeyboardSequence(at: target) == false)
    await #expect(throws: Writer.SaveError.unsupportedKeyboardSequence) {
      try await chain(document, sequence)
    }
  }
}

@Test func `chord chain saves preserve effective keyboard routes`() async throws {
  let prefix = Chain.Chord(keyCode: 12, modifiers: [.control])
  let suffix = Chain.Chord(keyCode: 13, modifiers: [])
  let chords = [prefix, suffix]
  var other = Workflow(
    id: "other",
    name: "Other",
    isEnabled: true,
    commands: Workflow.nextWindow.commands,
    keyboardActivation: .init(keyCode: 12, modifiers: [.control])
  )
  let shortcut = try snapshot(others: [other])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await chain(shortcut, .init(chords: [.init(keyCode: 12, modifiers: [.control, .function]), suffix]))
  }

  other.keyboardActivation = nil
  other.keyboardSequenceActivation = .init(chords: chords)
  let global = try snapshot(others: [other])
  let conflicts: [Chain] = [
    .init(chords: chords),
    .init(chords: chords, bundleIdentifier: app),
    .init(chords: [prefix, .init(keyCode: 14, modifiers: [])], bundleIdentifier: app, leaderKey: true),
    .init(chords: chords + [suffix]),
  ]
  for sequence in conflicts {
    await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
      try await chain(global, sequence)
    }
  }

  other.keyboardSequenceActivation = .init(chords: chords + [suffix], bundleIdentifier: app)
  let scoped = try snapshot(others: [other])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await chain(scoped, .init(chords: chords))
  }
  let divergent = try await chain(scoped, .init(chords: [prefix, .init(keyCode: 14, modifiers: [])]))
  #expect(divergent.document.file?.keyboardSequenceActivations().map(\.workflowID) == [target.workflowID, other.id])
}

@Test func `editor saves never replace newer bytes or recreate A deleted revision`() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()

  let chainTarget = Writer.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "chain")
  let unbound = Workflow(
    id: chainTarget.workflowID,
    name: "Chain",
    isEnabled: true,
    commands: Workflow.nextWindow.commands
  )
  let original = try snapshot(chord: .init(keyCode: 13, modifiers: [.control]), others: [unbound])
  try original.source.write(to: location.url)
  let staleChord = try await shortcut(original, keyCode: 12)
  let staleChain = try await Writer.prepareEdit(in: original) {
    try $0.setKeyboardSequence(at: chainTarget, sequence: .init(chords: [
      .init(keyCode: 12, modifiers: [.control]), .init(keyCode: 13, modifiers: []),
    ]))
  }
  let staleCopy = try await Writer.prepareEdit(in: original) { try $0.duplicateWorkflow(at: target, withID: "copy") }
  let staleSource = try await Writer.prepareEdit(in: original) {
    try $0.setInputSource(at: chainTarget, commandID: nil, inputSourceID: "com.example.Layout:en-US")
  }
  let addition = try await Writer.prepareNextWindowWorkflow(in: original, configurationID: "config", groupID: "group")
  try Writer.save(addition.edit, at: location)
  for staleEdit in [staleChord, staleChain, staleCopy, staleSource] {
    #expect(throws: Writer.SaveError.conflict) { try Writer.save(staleEdit, at: location) }
  }
  #expect(try Data(contentsOf: location.url) == addition.edit.document.source)
  #expect(addition.edit.document.configurations[0].groups[0].workflows.map(\.id) == [
    target.workflowID, chainTarget.workflowID, addition.address.workflowID,
  ])

  let copy = try await Writer.prepareEdit(in: addition.edit.document) { try $0.duplicateWorkflow(
    at: target,
    withID: "copy"
  ) }
  try Writer.save(copy, at: location)
  let saved = try #require(ConfigurationReader.load(from: location.url).file)
  #expect(saved.configurations[0].groups[0].workflows.last?.id == "copy")
  #expect(saved.keyboardActivations().map(\.workflowID) == [target.workflowID])
  #expect(!saved.requiresActivationReview)

  let freshSource = try await Writer.prepareEdit(in: copy.document) {
    try $0.setInputSource(at: chainTarget, commandID: nil, inputSourceID: "com.example.Layout:en-US")
  }
  try Writer.save(freshSource, at: location)
  #expect(try ConfigurationReader.load(from: location.url).source == freshSource.document.source)

  try FileManager.default.removeItem(at: location.url)
  for edit in [addition.edit, copy, staleSource, freshSource] {
    #expect(throws: Writer.SaveError.conflict) { try Writer.save(edit, at: location) }
  }
  #expect(!FileManager.default.fileExists(atPath: location.url.path))
}

@Test func `initial creation is minimal and never overwrites A file that appears`() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let first = try await Writer.prepareNextWindowWorkflow(in: nil, configurationID: "sample", groupID: "sample-group")
  let second = try await Writer.prepareNextWindowWorkflow(
    in: nil,
    configurationID: "other-sample",
    groupID: "other-group"
  )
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
  let empty = try ConfigurationReader
    .parse(Data(#"{"schemaVersion":1,"configurations":[],"requiresActivationReview":false}"#.utf8))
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
  chord: Chord? = nil, commands: [ConfigurationDocument.CommandRow] = Workflow.nextWindow.commands,
  others: [Workflow] = [],
) throws -> ConfigurationDocument {
  let workflow = Workflow(
    id: target.workflowID,
    name: "Target",
    isEnabled: true,
    commands: commands,
    keyboardActivation: chord
  )
  let group = ConfigurationDocument.Group(
    id: "group",
    name: "Group",
    symbol: "folder",
    color: "#000",
    isEnabled: true,
    workflows: [workflow] + others
  )
  let file = ConfigurationFile(
    configurations: [.init(id: "config", name: "Configuration", groups: [group])],
    requiresActivationReview: false
  )
  return try ConfigurationReader.parse(file.encoded())
}

private func workflowCall(to workflowID: String, kind: String = "runWorkflow") -> ConfigurationDocument.CommandRow {
  .init(
    id: "call", name: "Run Workflow", isEnabled: false, kind: kind,
    content: .runWorkflow(.init(
      workflowID: workflowID,
      meta: .init(id: "call", name: "Run Workflow", isEnabled: false)
    )),
  )
}

private func shortcut(
  _ document: ConfigurationDocument, keyCode: UInt16, modifiers: [Chord.Modifier] = [.control],
) async throws -> Writer.Edit {
  try await Writer.prepareEdit(in: document) {
    try $0.setKeyboardShortcut(at: target, keyCode: keyCode, modifiers: modifiers)
  }
}

private func chain(_ document: ConfigurationDocument, _ sequence: Chain) async throws -> Writer.Edit {
  try await Writer.prepareEdit(in: document) {
    try $0.setKeyboardSequence(at: target, sequence: sequence)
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
