import Configuration
import Foundation
import Testing

private let fixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .appending(path: "../../../Scripts/Fixtures/LegacyRepeatLastWorkflow.json")
  .standardizedFileURL

@Test func `repeat last imports for review but older opaque rows stay inert`() async throws {
  #expect(try ConfigurationReader.load(from: fixture).file == nil)
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: fixture).document
  #expect(pending.file?.requiresActivationReview == true)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  var file = try #require(approved.file)
  #expect(!file.requiresActivationReview)
  let repeatWorkflow = file.configurations[0].groups[0].workflows[0]
  guard case .repeatLastWorkflow = file.executionSupport(for: repeatWorkflow) else {
    Issue.record("Expected a standalone Repeat Last plan")
    return
  }

  let payload = try #require(repeatWorkflow.commands[0].legacyPayload)
  #expect(payload.source.contains(#""repeatLastWorkflow": {}"#))
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["repeat", "open", "last-app"])

  let opaque = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(#"""
  {"id":"old","name":"Repeat Last","kind":"builtInCommand","content":{"unsupported":{}}}
  """#.utf8))
  var oldImport = opaque
  oldImport.legacyPayload = payload
  file.configurations[0].groups[0].workflows[0].commands = [oldImport]
  let reopened = try ConfigurationReader.parse(JSONEncoder().encode(file))
  #expect(reopened.file?.activationReview().runnableWorkflows.map(\.id) == ["open", "last-app"])
}

@Test func `repeat last only installs an explicit ordinary chord and rejects mixed or nested runs`() async throws {
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: fixture).document
  var file = try #require(pending.file)
  var workflows = file.configurations[0].groups[0].workflows
  workflows[0].applicationActivationBundleID = "com.example.fixture"
  #expect(file.keyboardActivations().isEmpty)

  workflows[0].keyboardSequenceActivation = .init(chords: [
    .init(keyCode: 1, modifiers: [.control]), .init(keyCode: 2, modifiers: []),
  ])
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardSequenceActivations().isEmpty)

  workflows[0].keyboardSequenceActivation = nil
  workflows[0].keyboardModeActivation = .init(keyCode: 1, modifiers: [.control], modeID: "test")
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardActivations(activeModeID: "test").isEmpty)

  workflows[0].keyboardModeActivation = nil
  workflows[0].keyboardActivation = .init(keyCode: 1, modifiers: [.control])
  let call = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(#"""
  {"id":"call","name":"Call","content":{"runWorkflow":{"_0":{"workflowID":"repeat","meta":{"id":"call","name":"Call",\#
  "enabled":true}}}}}
  """#.utf8))
  workflows[1].commands = [call]
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardActivations().map(\.workflowID) == ["repeat"])
  guard case .unsupported = file.executionSupport(for: workflows[1]) else {
    Issue.record("A nested caller planned Repeat Last")
    return
  }

  workflows[0].commands.append(workflows[2].commands[0])
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardActivations().isEmpty)
  guard case .unsupported = file.executionSupport(for: workflows[0]) else {
    Issue.record("A mixed workflow planned Repeat Last")
    return
  }
}

@Test(arguments: [
  ("builtInCommand", #"{"repeatLastWorkflow":{"unknown":true}}"#),
  ("bundledCommand", #"{"unknown":{}}"#),
  ("systemCommand", #""missionControl""#),
  ("windowFocusCommand", #""moveFocusToNextWindowInStack""#),
  ("windowManagementCommand", #"{"center":{}}"#),
])
func `disabled legacy disqualifiers remain in repeat eligibility`(kind: String, action: String) throws {
  let source = Data(#"""
  [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"workflow","name":"Workflow","commands":[
      {"openCommand":{"path":"/Applications","meta":{"id":"open","name":"Open","enabled":true}}},
      {"\#(kind)":{"kind":\#(action),"meta":{"id":"disabled","name":"Disabled","enabled":false}}}
    ]}
  ]}]}]
  """#.utf8)
  let document = try ConfigurationReader.parse(source)
  let workflow = document.configurations[0].groups[0].workflows[0]
  #expect(workflow.commands[1].isEnabled == false)
  guard case let .steps(steps) = workflow.executionSupport else {
    Issue.record("The disabled row should not prevent ordinary execution")
    return
  }

  #expect(steps.count == 1)
  #expect(!workflow.hasOnlyRepeatableCommands)
}
