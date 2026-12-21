import ApplicationCatalog
import Commands
@testable import Configuration
import Foundation
import Testing

private typealias Writer = EditorFixture.Writer
private typealias Workflow = EditorFixture.Workflow
private typealias Chord = EditorFixture.Chord
private let target = EditorFixture.target
private let app = EditorFixture.app

@Test func `workflow enable changes preserve bindings and require review only for explicit activation`() async throws {
  let chord = Chord(keyCode: 12, modifiers: [.control])
  let original = try EditorFixture.snapshot(chord: chord)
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

  let unbound = try await Writer
    .prepareEdit(in: EditorFixture.snapshot()) { try $0.setWorkflowEnabled(false, at: target) }
  #expect(unbound.document.file?.requiresActivationReview == false)
}

@Test func `clearing a conflicting shortcut requires review and preserves legacy data`() async throws {
  let chord = Chord(keyCode: 12, modifiers: [.control])
  let other = Workflow(
    id: "other",
    name: "Other",
    isEnabled: true,
    commands: Workflow.nextWindow.commands,
    keyboardActivation: chord,
  )
  let legacy = LegacyJSON(#"[{"keyCode":42}]"#)
  let original = try await Writer.prepareEdit(in: EditorFixture.snapshot(chord: chord, others: [other])) {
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
  let original = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [first, second])
  let removed = try await Writer.prepareEdit(in: original) { try $0.removeCommand(first.id, at: target) }
  let file = try #require(removed.document.file)
  #expect(try file.workflow(at: target).commands.map(\.id) == [second.id])
  #expect(file.requiresActivationReview)

  let duplicate = try EditorFixture.snapshot(commands: [first, first])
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
  let original = try EditorFixture.snapshot(commands: rows)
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
    let document = try EditorFixture.snapshot(commands: rows)
    #expect(document.file?.canReorderCommands(at: target) == false)
    await #expect(throws: Writer.SaveError.commandNotFound) {
      try await Writer.prepareEdit(in: document) { try $0.moveCommand(row.id, direction: .down, at: target) }
    }
  }
  let original = try EditorFixture.snapshot(commands: [row, other])
  #expect(original.file?.canReorderCommands(at: target) == true)
  await #expect(throws: Writer.SaveError.commandNotFound) {
    try await Writer.prepareEdit(in: original) { try $0.moveCommand("missing", direction: .down, at: target) }
  }

  let duplicate = Workflow(id: target.workflowID, name: "Duplicate", isEnabled: true, commands: [row, other])
  let ambiguous = try EditorFixture.snapshot(commands: [row, other], others: [duplicate])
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
  let original = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [first, second])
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

private func boundWorkflow(
  commands: [ConfigurationDocument.CommandRow], other: Workflow,
) async throws -> ConfigurationDocument {
  try await Writer.prepareEdit(in: EditorFixture.snapshot(commands: commands, others: [other])) {
    try $0.editWorkflow(at: target) {
      $0.isEnabled = false
      $0.execution = "serial"
      $0.keyboardActivation = .init(keyCode: 12, modifiers: [.control], bundleIdentifier: app)
      $0.keyboardModeActivation = .init(keyCode: 13, modifiers: [.control], modeID: "example")
      $0.keyboardSequenceActivation = .init(chords: [
        .init(keyCode: 12, modifiers: [.control]),
        .init(keyCode: 13, modifiers: []),
      ])
      $0.applicationActivationBundleID = app
      $0.trigger = LegacyJSON(#"{"application":{"bundleIdentifier":"com.example.Editor"}}"#)
      $0.keyboardShortcuts = LegacyJSON(#"[{"keyCode":42}]"#)
    }
  }.document
}

@Test func `duplicating preserves typed commands while leaving the copy unbound`() async throws {
  let focus = Workflow.nextWindow.commands[0]
  let meta = Command.Metadata(
    delay: 0.5,
    id: "row",
    name: "Insertion",
    isEnabled: false,
    notification: .bezel,
    variableName: "result",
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
  let original = try await boundWorkflow(commands: [focus, text, call], other: other)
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
  checkCopiedCommands(copy, meta: meta, other: other)
}

private func checkCopiedCommands(_ copy: Workflow, meta: Command.Metadata, other: Workflow) {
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
    let original = try EditorFixture.snapshot(commands: [focus, row])
    var file = try #require(original.file)
    #expect(throws: Writer.SaveError.unsupportedWorkflowDuplication) {
      try file.duplicateWorkflow(at: target, withID: "copy")
    }
    #expect(try file.encoded() == original.source)
  }

  var file = try #require(EditorFixture.snapshot().file)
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
  var file = try #require(EditorFixture.snapshot(others: [duplicate]).file)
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
    keyboardActivation: chord,
  )
  let original = try EditorFixture.snapshot(chord: hasActivation ? chord : nil, others: [other])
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
  let original = try EditorFixture.snapshot()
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
