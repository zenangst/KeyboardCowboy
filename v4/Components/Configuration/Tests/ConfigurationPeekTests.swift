import Commands
@testable import Configuration
import Foundation
import Testing

@Test(arguments: [
  "eligible", "extraDisabled", "noChord", "passthrough", "mode", "sequence", "extraStep", "disabled",
  "invalidTarget", "self", "invalidOptions", "conflict", "legacyPayload", "ambiguousRow",
])
func `peek only resolves as one enabled step on an explicit consuming chord`(variant: String) throws {
  let fixture = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../../Scripts/Fixtures/SavedAppActivationWorkflow.json")
  var file = try #require(ConfigurationReader.load(from: fixture).file)
  var workflow = file.configurations[0].groups[0].workflows[0]
  workflow.applicationActivationBundleID = "com.example.source"

  let target = switch variant {
  case "invalidTarget": "$target"
  case "self": ConfigurationFile.serviceBundleIdentifier.uppercased()
  default: "com.apple.calculator"
  }
  var command = Command.Application(action: .peek, application: .init(
    bundleIdentifier: target, bundleName: "Calculator", path: "/System/Applications/Calculator.app",
  ))
  command.meta.id = "step"
  try configurePeek(&workflow, command: command, variant: variant)
  file.configurations[0].groups[0].workflows = [workflow]
  if variant == "conflict" {
    file.configurations[0].groups[0].workflows.append(.init(
      id: "conflict", name: "Conflict", isEnabled: true, commands: workflow.commands,
      keyboardActivation: workflow.keyboardActivation,
    ))
  }

  let routes = file.keyboardActivations(activeModeID: "layout")
  let isEditable = variant == "eligible" || variant == "extraDisabled"
  if isEditable || variant == "legacyPayload" || variant == "ambiguousRow" {
    #expect(routes.first?.peek?.application.bundleIdentifier == target)
    #expect(file.activationReview().keyboardActivations.first?.peek?.action == .peek)
  } else {
    #expect(routes.isEmpty)
  }
  #expect(file.keyboardSequenceActivations().isEmpty)
  #expect(file.applicationActivation() == nil)
  #expect(file.activationReview().runnableWorkflows.isEmpty)

  let address = ConfigurationWriter.WorkflowAddress(
    configurationID: file.configurations[0].id, groupID: file.configurations[0].groups[0].id, workflowID: workflow.id,
  )
  #expect((file.editableKeyboardPeek(at: address, commandID: "step") != nil) == isEditable)
  if !isEditable {
    let before = try file.encoded()
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardPeek) {
      try file.setKeyboardPeek(at: address, commandID: "step", application: command.application, modifiers: [])
    }
    #expect(try file.encoded() == before)
  }

  if variant == "eligible" { try checkNestedPeek(workflow, fixture: fixture) }
}

private func checkNestedPeek(_ workflow: ConfigurationDocument.Workflow, fixture: URL) throws {
  let nestedFixture = fixture.deletingLastPathComponent().appending(path: "SavedNestedWorkflow.json")
  var nested = try #require(ConfigurationReader.load(from: nestedFixture).file)
  var workflows = nested.configurations[0].groups[0].workflows
  workflows[0].keyboardActivation = workflow.keyboardActivation
  workflows[1].commands = workflow.commands
  nested.configurations[0].groups[0].workflows = workflows
  #expect(nested.keyboardActivations().isEmpty)
  #expect(nested.activationReview().runnableWorkflows.isEmpty)
}

private func configurePeek(
  _ workflow: inout ConfigurationDocument.Workflow, command: Command.Application, variant: String,
) throws {
  func row(_ command: Command.Application) throws -> ConfigurationDocument.CommandRow {
    let payload = try #require(try String(data: JSONEncoder().encode(command), encoding: .utf8))
    return try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data("""
    {"id":"step","name":"Step","content":{"application":{"_0":\(payload)}}}
    """.utf8))
  }
  var peek = command
  if variant == "disabled" { peek.meta.isEnabled = false }
  if variant == "invalidOptions" { peek.modifiers = [.background] }
  workflow.commands = try [row(peek)]
  switch variant {
  case "noChord": workflow.keyboardActivation = nil
  case "passthrough": workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.command])
  case "mode":
    workflow.keyboardActivation = nil
    workflow.keyboardModeActivation = .init(keyCode: 12, modifiers: [.command], modeID: "layout", consumesInput: true)
  case "sequence":
    workflow.keyboardActivation = nil
    workflow.keyboardSequenceActivation = .init(chords: [
      .init(keyCode: 12, modifiers: [.command]), .init(keyCode: 1, modifiers: []),
    ])
  case "extraStep", "extraDisabled", "ambiguousRow":
    var extra = command
    extra.meta.id = variant == "ambiguousRow" ? "step" : "extra-step"
    extra.action = .open
    extra.meta.isEnabled = variant == "extraStep"
    if variant == "ambiguousRow" {
      try workflow.commands.append(row(extra))
    } else {
      workflow.commands.append(.init(
        id: "extra-step",
        name: "Extra step",
        isEnabled: nil,
        kind: nil,
        content: .application(extra),
      ))
    }
  case "legacyPayload": workflow.commands[0].legacyPayload = .init(#"{"unknown":"value"}"#)
  default: break
  }
}

@Test func `editing saved keyboard peek preserves chord and requires review`() async throws {
  let fixture = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../../Scripts/Fixtures/SavedAppActivationWorkflow.json")
  var file = try #require(ConfigurationReader.load(from: fixture).file)
  let address = ConfigurationWriter.WorkflowAddress(
    configurationID: "app-activation-fixture", groupID: "app-activation", workflowID: "open-calculator",
  )
  let original = try file.workflow(at: address)
  let chord = try #require(original.keyboardActivation)
  let peek = Command.Application(id: "peek", name: "Peek Metadata", action: .peek, application: .init(
    bundleIdentifier: "com.apple.calculator", bundleName: "Calculator", path: "",
  ))
  try installPeek(&file, at: address, chord: chord, peek: peek)
  let snapshot = try ConfigurationReader.parse(file.encoded())
  let unchanged = try await ConfigurationWriter.prepareEdit(in: snapshot) {
    try $0.setKeyboardPeek(at: address, commandID: "peek", application: peek.application, modifiers: peek.modifiers)
  }
  #expect(unchanged.document.source == snapshot.source)
  #expect(unchanged.document.file?.requiresActivationReview == false)

  #expect(throws: ConfigurationWriter.SaveError.invalidKeyboardPeekTarget) {
    try file.setKeyboardPeek(at: address, commandID: "peek", application: .init(
      bundleIdentifier: ConfigurationFile.serviceBundleIdentifier.uppercased(), bundleName: "Service", path: "",
    ), modifiers: [])
  }
  #expect(throws: ConfigurationWriter.SaveError.invalidKeyboardPeekModifiers) {
    try file.setKeyboardPeek(at: address, commandID: "peek", application: peek.application, modifiers: [.hidden])
  }
  #expect(try file.encoded() == snapshot.source)

  let edit = try await ConfigurationWriter.prepareEdit(in: snapshot) {
    try $0.setKeyboardPeek(at: address, commandID: "peek", application: .init(
      bundleIdentifier: "com.apple.TextEdit", bundleName: "TextEdit", path: "",
    ), modifiers: [.onlyIfNotRunning, .waitForAppToLaunch])
  }
  try checkEditedPeek(edit, address: address, chord: chord, peek: peek)
}

private func installPeek(
  _ file: inout ConfigurationFile, at address: ConfigurationWriter.WorkflowAddress,
  chord: ConfigurationDocument.Workflow.KeyboardActivation, peek: Command.Application,
) throws {
  try file.editWorkflow(at: address) { workflow in
    workflow.keyboardActivation = .init(
      keyCode: chord.keyCode, modifiers: chord.modifiers, bundleIdentifier: "com.example.source", consumesInput: true,
    )
    workflow.commands = [
      .init(id: "peek", name: "Peek Row", isEnabled: true, kind: "applicationCommand", content: .application(peek)),
      .init(
        id: "opaque",
        name: "Disabled legacy",
        isEnabled: false,
        kind: nil,
        content: .unsupported,
        legacyPayload: .init(#"{"futureOption":true}"#),
      ),
    ]
  }
}

private func checkEditedPeek(
  _ edit: ConfigurationWriter.Edit, address: ConfigurationWriter.WorkflowAddress,
  chord: ConfigurationDocument.Workflow.KeyboardActivation, peek: Command.Application,
) throws {
  let edited = try #require(edit.document.file)
  #expect(edited.requiresActivationReview)
  let workflow = try edited.workflow(at: address)
  let route = try #require(edited.activationReview().keyboardActivations.first)
  #expect(route.chord.keyCode == chord.keyCode)
  #expect(route.chord.modifiers == chord.modifiers)
  #expect(route.chord.bundleIdentifier == "com.example.source")
  #expect(route.chord.consumesInput == true)
  #expect(route.peek?.action == .peek)
  #expect(route.peek?.application.bundleIdentifier == "com.apple.TextEdit")
  #expect(route.peek?.modifiers == [.onlyIfNotRunning, .waitForAppToLaunch])
  #expect(route.peek?.meta.id == peek.meta.id)
  #expect(route.peek?.meta.name == peek.meta.name)
  #expect(workflow.commands.first?.id == "peek")
  #expect(workflow.commands.first?.name == "Peek Row")
  #expect(workflow.commands.first?.isEnabled == true)
  #expect(workflow.commands.first?.kind == "applicationCommand")
  #expect(workflow.commands.last?.legacyPayload?.source == #"{"futureOption":true}"#)
  #expect(edited.executionSupport(for: workflow).editorRunBlocker == .unsupported)
  #expect(edited.activationReview().runnableWorkflows.isEmpty)
}

@Test func `creating a keyboard peek requires activation review and makes its chord consuming`() throws {
  let fixture = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../../Scripts/Fixtures/SavedAppActivationWorkflow.json")
  var file = try #require(ConfigurationReader.load(from: fixture).file)
  let address = ConfigurationWriter.WorkflowAddress(
    configurationID: "app-activation-fixture", groupID: "app-activation", workflowID: "open-calculator",
  )
  try file.editWorkflow(at: address) { workflow in
    workflow.commands = []
    workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.function, .shift], consumesInput: false)
  }
  try file.checkKeyboardPeekEligibility(at: address)
  try file.setKeyboardPeek(at: address, commandID: nil, application: .init(
    bundleIdentifier: "com.apple.calculator", bundleName: "Calculator", path: "/System/Applications/Calculator.app",
  ), modifiers: [.onlyIfNotRunning])

  let workflow = try file.workflow(at: address)
  #expect(workflow.keyboardActivation?.consumesInput == true)
  #expect(workflow.keyboardPeek?.application.bundleIdentifier == "com.apple.calculator")
  #expect(file.requiresActivationReview)
  #expect(
    file.activationReview().keyboardActivations.first?.peek?.application.bundleIdentifier == "com.apple.calculator",
  )
}
