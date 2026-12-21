import Commands
@testable import Configuration
import Foundation
import Testing

@Test func `legacy AX description buttons import as read-only standalone manual steps`() async throws {
  let legacyFixture = manualActionsFixture.deletingLastPathComponent()
    .appending(path: "../../../Fixtures/json/designTime.json")
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: legacyFixture).document
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  let file = try #require(approved.file)
  let workflows = file.configurations.flatMap(\.groups).flatMap(\.workflows)
  let standalone = try #require(workflows.first { $0.id == "C140D458-B784-461A-BEF2-C4AA7F30398B" })
  let row = try #require(standalone.commands.first)
  let payload = try #require(row.legacyPayload)
  #expect(payload.source.contains("58F34DB1-A24E-441F-85E8-37762A89A5CD"))
  #expect(row.editableUIElementButton == nil)
  guard case let .steps(steps) = file.executionSupport(for: standalone),
        steps.count == 1, case let .uiElement(command) = steps.first
  else {
    Issue.record("Expected one standalone UI Element step")
    return
  }

  #expect(command.property == .description && command.value == "Stop Capture")
  #expect(command.meta.id == row.id)
  #expect(standalone.executionSupport.editorRunBlocker == .requiresExternalContext)
  #expect(file.activationReview().runnableWorkflows.contains { $0.id == standalone.id })

  let composed = try #require(workflows.first {
    $0.commands.contains { $0.id == "D85500DD-D628-4122-B1BD-19C0855E22FC" }
  })
  guard case .unsupported = file.executionSupport(for: composed) else {
    Issue.record("Expected the composed UI Element workflow to remain unsupported")
    return
  }
}

@Test(arguments: [
  (Command.UIElement.Role.radioButton, Command.UIElement.Property.identifier, "fixture.open"),
  (.popUpButton, .identifier, "fixture.open"),
  (.menuButton, .identifier, "fixture.open"),
  (.staticText, .value, "  Stop Capture  "),
  (.wildcard, .title, "  Continue  "),
  (.wildcard, .description, "Continue"),
  (.wildcard, .identifier, "fixture.continue"),
])
func `legacy exact AX matches round trip as standalone manual steps`(
  role: Command.UIElement.Role, property: Command.UIElement.Property, value: String,
) async throws {
  let payload = """
  {"uiElementCommand":{"meta":{"id":"button","name":"Open","enabled":true},"predicates":[\
  {"id":"predicate","kind":"\(role.rawValue)","compare":{"equals":{}},"properties":["\(property.rawValue)"],\
  "value":"\(value)","extra":{"keep":true}}]}}
  """
  let source = Data("""
  [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"workflow","name":"Open","commands":[\(payload)]}
  ]}]}]
  """.utf8)
  let legacy = try ConfigurationReader.parse(source)
  let legacyRow = try #require(legacy.configurations.first?.groups.first?.workflows.first?.commands.first)
  guard case let .uiElement(parsed) = legacyRow.content else {
    Issue.record("Expected the legacy role to parse as a UI Element")
    return
  }

  #expect(parsed.role == role && parsed.property == property && parsed.value == value)

  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try source.write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  #expect(pending.file?.requiresActivationReview == true)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  var file = try #require(ConfigurationReader.parse(approved.source).file)
  #expect(!file.requiresActivationReview)
  file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(
    keyCode: 12,
    modifiers: [.command],
    consumesInput: true,
  )
  file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  var workflow = file.configurations[0].groups[0].workflows[0]
  #expect(workflow.commands.first?.legacyPayload?.source == payload)
  #expect(workflow.commands.first?.editableUIElementButton == nil)
  let support = file.executionSupport(for: workflow)
  guard case let .steps(steps) = support, steps.count == 1, case let .uiElement(planned) = steps.first else {
    Issue.record("Expected one manual UI Element step")
    return
  }

  #expect(planned.role == role && planned.property == property && planned.value == value)
  #expect(support.editorRunBlocker == .requiresExternalContext)
  #expect(file.activationReview().runnableWorkflows.map(\.id) == [workflow.id])
  #expect(file.keyboardActivations().isEmpty && file.applicationActivation() == nil)

  workflow.commands.append(legacyRow)
  guard case .unsupported = file.executionSupport(for: workflow) else {
    Issue.record("Expected duplicate UI command IDs to stay unsupported")
    return
  }
}

@Test(arguments: [
  #"{"kind":"staticText","compare":{"contains":{}},"properties":["value"],"value":"Target"}"#,
  #"{"kind":"staticText","compare":{"equals":{}},"properties":["value","title"],"value":"Target"}"#,
  #"{"kind":"staticText","compare":{"equals":{}},"properties":["description"],"value":"Target"}"#,
  #"{"kind":"staticText","compare":{"equals":{}},"properties":["value"],"value":7}"#,
  #"{"kind":"any","compare":{"equals":{}},"properties":["value"],"value":"Target"}"#,
  #"{"kind":"*","compare":{"equals":{}},"properties":["value"],"value":"Target"}"#,
  #"{"kind":"*","compare":{"hasSuffix":{}},"properties":["title"],"value":"Target"}"#,
  #"{"kind":"menuButton","compare":{"hasSuffix":{}},"properties":["description"],"value":"Target"}"#,
  #"{"kind":"*","compare":{"equals":{}},"properties":["title","description"],"value":"Target"}"#,
  #"""
  {"kind":"*","compare":{"equals":{}},"properties":["title"],"value":"First"},{"id":"other","kind":"*",\#
  "compare":{"equals":{}},"properties":["title"],"value":"Second"}
  """#,
])
func `legacy UI Elements reject unsupported roles and predicate shapes`(predicate: String) throws {
  let source = Data("""
  [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"workflow","name":"Target","commands":[{"uiElementCommand":{
      "meta":{"id":"target","name":"Target","enabled":true},
      "predicates":[{"id":"predicate",\(predicate.dropFirst())]
    }}]}
  ]}]}]
  """.utf8)
  let document = try ConfigurationReader.parse(source)
  let workflow = try #require(document.configurations.first?.groups.first?.workflows.first)
  guard case .unsupported = workflow.commands.first?.content, case .unsupported = workflow.executionSupport else {
    Issue.record("Expected unsupported UI Element predicate")
    return
  }
}

@Test(arguments: [Command.UIElement.Role.button, .wildcard])
func `UI Element identifiers allow button chains but not mixed or nested effects`(role: Command.UIElement.Role) throws {
  let source = try String(contentsOf: manualActionsFixture, encoding: .utf8)
    .replacingOccurrences(of: #"["title"]"#, with: #"["identifier"]"#)
    .replacingOccurrences(of: #""kind": "button""#, with: "\"kind\": \"\(role.rawValue)\"")
  let document = try ConfigurationReader.parse(Data(source.utf8))
  let workflows = document.configurations[0].groups[0].workflows
  let button = try #require(workflows.last)
  guard case let .steps(steps) = button.executionSupport, case let .uiElement(command) = steps.first else {
    Issue.record("Expected a standalone identifier match")
    return
  }

  #expect(command.role == role && command.property == .identifier)
  var sequence = button
  sequence.commands.append(workflows[0].commands[0])
  guard case .unsupported = sequence.executionSupport else {
    Issue.record("Expected a mixed UI Element sequence to be unsupported")
    return
  }

  sequence.commands[1] = .init(
    id: "disabled",
    name: "Archived",
    isEnabled: false,
    kind: "future",
    content: .unsupported,
  )
  guard case let .steps(single) = sequence.executionSupport else {
    Issue.record("Disabled siblings must not block the only enabled button")
    return
  }

  #expect(single.count == 1)
  let next = Command.UIElement(property: .title, value: "Next", meta: .init(id: "next", name: "Next"))
  sequence.commands.append(.init(
    id: next.id,
    name: next.name,
    isEnabled: true,
    kind: "uiElementCommand",
    content: .uiElement(next),
  ))
  guard case let .steps(chain) = sequence.executionSupport else {
    Issue.record("Expected a manual button chain")
    return
  }

  #expect(chain.count == 2)
  #expect(!sequence.executionSupport.supportsKeyboardActivation)

  let nested = manualActionsFixture.deletingLastPathComponent().appending(path: "SavedNestedWorkflow.json")
  var file = try #require(ConfigurationReader.load(from: nested).file)
  file.configurations[0].groups[0].workflows[1].commands = button.commands
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["child"])
}
