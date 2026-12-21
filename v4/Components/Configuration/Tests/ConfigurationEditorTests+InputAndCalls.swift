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
  let original = try EditorFixture.snapshot(chord: chord, commands: [row, neighbor])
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
  let original = try EditorFixture.snapshot()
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
  let duplicates = try EditorFixture.snapshot(commands: [other, row, row])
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
  let original = try EditorFixture.snapshot(
    chord: .init(keyCode: 12, modifiers: [.control]),
    commands: [row, unsupported],
    others: candidates,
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
  let call = EditorFixture.workflowCall(to: "missing")
  let document = try EditorFixture.snapshot(commands: [call], others: [valid, duplicate, emptyID])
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

  for rows in [[EditorFixture.workflowCall(to: "missing", kind: "builtInCommand")], [call, call]] {
    try file.editWorkflow(at: target) { $0.commands = rows }
    #expect(throws: Writer.SaveError.unsupportedWorkflowCall) {
      try file.setWorkflowCall(at: target, commandID: call.id, workflowID: valid.id)
    }
  }
}

@Test(arguments: ["target", "direct", "indirect", "loop"])
func `retargeting rejects cycles even through disabled calls`(candidate: String) throws {
  let call = EditorFixture.workflowCall(to: "valid")
  let direct = Workflow(
    id: "direct",
    name: "Direct",
    isEnabled: true,
    commands: [EditorFixture.workflowCall(to: target.workflowID)],
  )
  let indirect = Workflow(
    id: "indirect",
    name: "Indirect",
    isEnabled: true,
    commands: [EditorFixture.workflowCall(to: direct.id)],
  )
  let loop = Workflow(id: "loop", name: "Loop", isEnabled: true, commands: [EditorFixture.workflowCall(to: "loop")])
  let document = try EditorFixture.snapshot(commands: [call], others: [direct, indirect, loop])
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
  let original = try EditorFixture.snapshot(chord: chord, commands: originalCommands, others: [unselected, selected])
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
  let direct = Workflow(
    id: "direct",
    name: "Direct",
    isEnabled: true,
    commands: [EditorFixture.workflowCall(to: target.workflowID)],
  )
  let indirect = Workflow(
    id: "indirect",
    name: "Indirect",
    isEnabled: true,
    commands: [EditorFixture.workflowCall(to: direct.id)],
  )
  let original = try EditorFixture.snapshot(others: [duplicate, duplicate, direct, indirect])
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
