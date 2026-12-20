import Configuration
import Foundation
import Testing

private let fixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .appending(path: "Scripts/Fixtures/SavedNestedWorkflow.json")

@Test func `nested workflow fixture plans the child inline`() throws {
  let document = try ConfigurationReader.load(from: fixture)
  let file = try #require(document.file)
  let parent = file.configurations[0].groups[0].workflows[0]
  guard case let .steps(steps) = file.executionSupport(for: parent), steps.count == 2,
        case let .runWorkflow(call, child) = steps[0], child.count == 1,
        case let .shortcut(shortcut) = child[0], case let .text(text) = steps[1]
  else {
    Issue.record("Expected Shortcut child followed by parent Text")
    return
  }

  #expect(call.workflowID == "child")
  #expect(shortcut.meta.variableName == "result")
  #expect(text.input == "[$result]")
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["parent", "child"])
}

@Test func `nested workflow calls remain manual even when their child is trigger eligible`() throws {
  let document = try ConfigurationReader.load(from: fixture)
  var file = try #require(document.file)
  let focusDocument = try ConfigurationReader.load(
    from: fixture.deletingLastPathComponent().appending(path: "SavedWindowFocusWorkflow.json"),
  )
  let focus = focusDocument.configurations[0].groups[0].workflows[0].commands
  var workflows = file.configurations[0].groups[0].workflows
  let call = workflows[0].commands[0]
  workflows[0].keyboardActivation = .init(keyCode: 12, modifiers: [.control])
  workflows[0].applicationActivationBundleID = "com.example.fixture"
  workflows[0].commands = focus
  workflows[1].commands = focus
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardActivations().map(\.workflowID) == ["parent"])
  #expect(file.applicationActivation()?.workflowID == "parent")

  file.configurations[0].groups[0].workflows[0].commands = [call]
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["parent", "child"])
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.applicationActivation() == nil)
}

@Test(arguments: ["missing", "duplicate", "disabled", "disabledGroup", "cycle", "unsupported", "tooManyCalls"])
func `invalid nested workflow graphs are rejected before execution`(reason: String) throws {
  let document = try ConfigurationReader.load(from: fixture)
  var file = try #require(document.file)
  var workflows = file.configurations[0].groups[0].workflows
  switch reason {
  case "missing": workflows.removeLast()
  case "duplicate": workflows.append(workflows[1])
  case "disabled":
    var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(workflows[1])) as? [String: Any])
    fields["isEnabled"] = false
    workflows[1] = try JSONDecoder().decode(
      ConfigurationDocument.Workflow.self, from: JSONSerialization.data(withJSONObject: fields),
    )
  case "disabledGroup":
    let disabledGroup = Data(#"""
    {"id":"disabled","name":"Disabled","symbol":"","color":"","isEnabled":false,"workflows":[]}
    """#.utf8)
    var group = try JSONDecoder().decode(ConfigurationDocument.Group.self, from: disabledGroup)
    group.workflows = [workflows.removeLast()]
    file.configurations[0].groups.append(group)
  case "cycle": workflows[1].commands = [workflows[0].commands[0]]
  case "tooManyCalls": workflows[0].commands = Array(repeating: workflows[0].commands[0], count: 257)
  default:
    let invalid = Data(#"{"id":"bad","name":"Bad","content":{"unsupported":{}}}"#.utf8)
    workflows[1].commands = try [JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: invalid)]
  }
  file.configurations[0].groups[0].workflows = workflows
  guard case .unsupported = file.executionSupport(for: workflows[0]) else {
    Issue.record("Expected \(reason) to reject the parent workflow")
    return
  }

  #expect(!file.activationReview().runnableWorkflows.contains { $0.id == "parent" })
}

@Test func `nested workflow can read parent variables and produce open destinations`() throws {
  let document = try ConfigurationReader.load(from: fixture)
  var file = try #require(document.file)
  var workflows = file.configurations[0].groups[0].workflows
  let parentProducer = Data(#"""
  {"id":"url","name":"URL","content":{"open":{"_0":{"path":"https://example.com/","meta":{"id":"url","name":"",\#
  "enabled":true,"variableName":"url"}}}}}
  """#.utf8)
  let childOpen = Data(#"""
  {"id":"child-open","name":"Child Open","content":{"open":{"_0":{"path":"$url","meta":{"id":"child-open","name":"",\#
  "enabled":true,"variableName":"childURL"}}}}}
  """#.utf8)
  let parentOpen = Data(#"""
  {"id":"parent-open","name":"Parent Open","content":{"open":{"_0":{"path":"$childURL","meta":{"id":"parent-open",\#
  "name":"","enabled":true}}}}}
  """#.utf8)
  func row(_ data: Data) throws -> ConfigurationDocument.CommandRow {
    try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: data)
  }
  workflows[0].commands = try [row(parentProducer), workflows[0].commands[0], row(parentOpen)]
  workflows[1].commands = try [row(childOpen)]
  file.configurations[0].groups[0].workflows = workflows
  guard case let .steps(steps) = file.executionSupport(for: workflows[0]) else {
    Issue.record("Expected Open references to resolve structurally across the call")
    return
  }

  #expect(steps.count == 3)
  guard case .unsupported = file.executionSupport(for: workflows[1]) else {
    Issue.record("Child must not assume inherited variables when run by itself")
    return
  }
}

@Test func `Open can use an earlier called workflow output`() throws {
  let saved = try ConfigurationReader.load(from: fixture)
  var file = try #require(saved.file)
  let address = ConfigurationWriter.WorkflowAddress(configurationID: "fixture", groupID: "nested", workflowID: "parent")
  let path = "$result"
  try file.setOpenCommand(at: address, commandID: nil, path: path, application: nil)
  let workflow = try file.workflow(at: address)
  let row = try #require(workflow.commands.last)
  #expect(file.editableOpenCommand(at: address, commandID: row.id)?.path == path)
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["parent", "child"])
}
