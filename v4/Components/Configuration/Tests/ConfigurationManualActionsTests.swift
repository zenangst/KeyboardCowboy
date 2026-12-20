import Commands
@testable import Configuration
import Foundation
import Testing

private let fixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .appending(path: "../../../Scripts/Fixtures/LegacyManualActions.json")
  .standardizedFileURL

@Test(arguments: [true, false])
func `archived exact UI Element becomes manual-only without changing its saved row`(sameEnabled: Bool) async throws {
  let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: path) }
  let source = #"""
  [{"id":"config","name":"Example","groups":[{"id":"group","name":"Group","workflows":[{
    "id":"workflow","name":"Target","commands":[{"uiElementCommand":{
      "meta":{"id":"button","name":"Select","enabled":true},
      "predicates":[{"id":"predicate","kind":"*","compare":{"equals":{}},"properties":["description"],\#
  "value":"Fixture"}]
    }}]
  }]}]}]
  """#
  try Data(source.utf8).write(to: path)
  var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: path).document.file)
  let row = file.configurations[0].groups[0].workflows[0].commands[0]
  file.configurations[0].groups[0].workflows[0].commands[0] = .init(
    id: row.id, name: row.name, isEnabled: sameEnabled, kind: row.kind, content: .unsupported,
    legacyPayload: row.legacyPayload,
  )
  let opaque = try JSONEncoder().encode(file)
  let restored = try ConfigurationReader.parse(opaque)
  let workflow = try #require(restored.configurations.first?.groups.first?.workflows.first)
  #expect(restored.source == opaque)
  #expect(workflow.commands[0].legacyPayload?.source == row.legacyPayload?.source)
  #expect(workflow.commands[0].isEnabled == sameEnabled)
  #expect(restored.file?.keyboardActivations().isEmpty == true)
  if sameEnabled {
    guard case let .uiElement(expected) = row.content, case let .uiElement(actual) = workflow.commands[0].content else {
      Issue.record("Expected the archived UI Element to be restored")
      return
    }

    #expect(actual == expected)
  } else {
    guard case .unsupported = workflow.commands[0].content
    else { Issue.record("Changed enable state must remain opaque"); return }
  }
}

@Test func `legacy manual actions round trip through approval`() async throws {
  #expect(try ConfigurationReader.load(from: fixture).file == nil)
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: fixture).document
  #expect(pending.file?.requiresActivationReview == true)
  let approval = try await ConfigurationWriter.prepareActivationApproval(in: pending)
  let decoded = try ConfigurationReader.parse(approval.document.source)
  var file = try #require(decoded.file)
  #expect(!file.requiresActivationReview)
  let workflows = file.configurations[0].groups[0].workflows
  guard case let .steps(mouseSteps) = file.executionSupport(for: workflows[0]),
        case let .mouseClick(click) = mouseSteps.first,
        case let .steps(menuSteps) = file.executionSupport(for: workflows[1]),
        case let .menuBar(menu) = menuSteps.first,
        case let .steps(appSteps) = file.executionSupport(for: workflows[2]),
        case let .activateLastApplication(lastApp) = appSteps.first,
        case let .steps(uiSteps) = file.executionSupport(for: workflows[3]),
        case let .uiElement(button) = uiSteps.first
  else {
    Issue.record("Expected round-tripped Mouse, Menu Bar, Activate Last Application, and UI Element steps")
    return
  }

  #expect(mouseSteps.count == 1 && menuSteps.count == 1 && appSteps.count == 1 && uiSteps.count == 1)
  #expect(click.kind == .click(.focused(.center)))
  #expect(click.meta.variableName == "clicked")
  #expect(menu.application?.bundleIdentifier == "com.example.fixture")
  #expect(menu.tokens == [.menuItem(name: "File"), .menuItems(name: "New Window", fallbackName: "New")])
  #expect(lastApp.id == "last-app" && lastApp.delay == 10)
  #expect(button.property == .title && button.value == "Continue" && button.id == "ui-element")
  #expect(workflows.allSatisfy { $0.commands[0].legacyPayload != nil })

  for index in workflows.indices {
    file.configurations[0].groups[0].workflows[index].applicationActivationBundleID = "com.example.fixture"
    file.configurations[0].groups[0].workflows[index].keyboardActivation = .init(
      keyCode: UInt16(index), modifiers: [.control], consumesInput: true,
    )
  }
  #expect(file.activationReview().runnableWorkflows.map(\.id) == [
    "saved-mouse",
    "saved-menu",
    "saved-last-app",
    "saved-ui-element"
  ])
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardActivations().isEmpty)
}

@Test(arguments: ["click", "rightClick", "doubleClick"])
func `legacy relative mouse clicks round trip as manual actions`(kind: String) async throws {
  let source = try String(contentsOf: fixture, encoding: .utf8)
    .replacingOccurrences(of: #""click""#, with: "\"\(kind)\"")
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }

  let pending = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let approval = try await ConfigurationWriter.prepareActivationApproval(in: pending)
  var file = try #require(try ConfigurationReader.parse(approval.document.source).file)
  file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 12, modifiers: [.control])
  let workflow = file.configurations[0].groups[0].workflows[0]
  let support = file.executionSupport(for: workflow)
  guard case let .steps(steps) = support, steps.count == 1, case let .mouseClick(command) = steps.first else {
    Issue.record("Expected one saved mouse click")
    return
  }

  switch command.kind {
  case .click(.focused(.center)): #expect(kind == "click")
  case .rightClick(.focused(.center)): #expect(kind == "rightClick")
  case .doubleClick(.focused(.center)): #expect(kind == "doubleClick")
  default: Issue.record("Expected a center anchor")
  }
  #expect(command.meta.variableName == "clicked")
  #expect(workflow.commands.first?.legacyPayload?.source.contains("\"\(kind)\"") == true)
  #expect(workflow.hasOnlyRepeatableCommands == (kind == "click"))
  #expect(file.activationReview().runnableWorkflows.contains { $0.id == workflow.id })
  #expect(support.editorRunBlocker == .requiresExternalContext)
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardActivations().isEmpty)
}

@Test(arguments: ["click", "rightClick", "doubleClick"])
func `legacy absolute mouse clicks import as read-only manual actions`(kind: String) async throws {
  let source = try String(contentsOf: fixture, encoding: .utf8)
    .replacingOccurrences(of: #""click""#, with: "\"\(kind)\"")
    .replacingOccurrences(of: #""center": {}"#, with: #""custom": {"x": -50, "y": 60}"#)
    .replacingOccurrences(
      of: #""mouseCommand": {"#,
      with: #""mouseCommand": {"future": 123456789012345678901234567890,"#
    )
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }

  let pending = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  #expect(pending.file?.requiresActivationReview == true)
  let approval = try await ConfigurationWriter.prepareActivationApproval(in: pending)
  var file = try #require(try ConfigurationReader.parse(approval.document.source).file)
  file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 12, modifiers: [.control])
  let workflow = file.configurations[0].groups[0].workflows[0]
  let row = try #require(workflow.commands.first)
  let support = file.executionSupport(for: workflow)
  guard case let .mouse(saved) = row.content,
        case let .steps(steps) = support, steps.count == 1, case let .mouseClick(command) = steps.first
  else {
    Issue.record("Expected one saved absolute mouse click")
    return
  }

  switch command.kind {
  case .click(.focused(.custom(x: -50, y: 60))): #expect(kind == "click")
  case .rightClick(.focused(.custom(x: -50, y: 60))): #expect(kind == "rightClick")
  case .doubleClick(.focused(.custom(x: -50, y: 60))): #expect(kind == "doubleClick")
  default: Issue.record("Expected unchanged absolute coordinates")
  }
  #expect(saved == command)
  #expect(command.meta.variableName == "clicked")
  #expect(row.legacyPayload?.source.contains(#""future": 123456789012345678901234567890"#) == true)
  #expect(row.legacyPayload?.source == pending.configurations[0].groups[0].workflows[0].commands[0].legacyPayload?
    .source)
  #expect(row.editableMouseClick == nil)
  #expect(!workflow.hasOnlyRepeatableCommands)
  #expect(file.activationReview().runnableWorkflows.contains { $0.id == workflow.id })
  #expect(support.editorRunBlocker == .requiresExternalContext)
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardActivations().isEmpty)
}

@Test(arguments: [
  ("saved-menu", #""New Window""#, #"" ""#),
  ("saved-menu", #""com.example.fixture""#, #""*.*.current""#),
  ("saved-last-app", #""activateLastApplication""#, #""hideAllApps""#),
  ("saved-ui-element", #""button""#, #""staticText""#),
  ("saved-ui-element", #""equals""#, #""contains""#),
  ("saved-ui-element", #"["title"]"#, #"["title", "identifier"]"#),
  ("saved-ui-element", #"["title"]"#, #"["value"]"#),
  ("saved-ui-element", #""Continue""#, #"" \t ""#),
  ("saved-ui-element", #""predicates": ["#, #""predicates": [{}, "#),
])
func `legacy manual actions reject unsupported variants`(id: String, original: String, replacement: String) throws {
  let source = try String(contentsOf: fixture, encoding: .utf8).replacingOccurrences(of: original, with: replacement)
  let document = try ConfigurationReader.parse(Data(source.utf8))
  let workflow = try #require(document.configurations[0].groups[0].workflows.first { $0.id == id })
  guard case .unsupported = workflow.commands[0].content, case .unsupported = workflow.executionSupport else {
    Issue.record("Expected the unsupported variant to prevent execution")
    return
  }
}

@Test func `manual action planning rejects unsupported typed rows and keeps opaque rows inert`() async throws {
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: fixture).document
  let rows = [
    #"""
    {"id":"mouse","name":"Double","kind":"mouseCommand","content":{"unsupported":{}},
      "legacyPayload":"{\"mouseCommand\":{\"kind\":{\"doubleClick\":{\"_0\":{\"focused\":{\"_0\":{\"custom\":{\"x\":\#
    50,\"y\":50}}}}}},\"meta\":{\"id\":\"mouse\",\"name\":\"Double\",\"enabled\":true}}}"}
    """#,
    #"""
    {"id":"menu","name":"Empty","content":{"menuBar":{"_0":{
      "tokens":[],"meta":{"id":"menu","name":"Empty","enabled":true}
    }}}}
    """#,
    #"""
    {"id":"last-app","name":"Last App","kind":"systemCommand","content":{"unsupported":{}},
      "legacyPayload":"{\"systemCommand\":{\"kind\":\"activateLastApplication\",\"meta\":{\"id\":\"last-app\",\#
    \"name\":\"Last App\",\"enabled\":true}}}"}
    """#,
    #"""
    {"id":"ui-element","name":"Press Continue","kind":"uiElementCommand","content":{"unsupported":{}},
      "legacyPayload":"{\"uiElementCommand\":{\"meta\":{\"id\":\"ui-element\",\"name\":\"Press Continue\",\#
    \"enabled\":true},\"predicates\":[{\"id\":\"predicate\",\"kind\":\"button\",\"compare\":{\"equals\":{}},\#
    \"properties\":[\"title\"],\"value\":\"Continue\"}]}}"}
    """#,
  ]
  let commands = try rows.map {
    try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data($0.utf8))
  }
  let edited = try await ConfigurationWriter.prepareEdit(in: pending) { file in
    for index in commands.indices {
      file.configurations[0].groups[0].workflows[index].commands = [commands[index]]
    }
  }.document
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: edited).document
  #expect(approved.file?.activationReview().runnableWorkflows.isEmpty == true)
}

@Test func `legacy AX description buttons import as read-only standalone manual steps`() async throws {
  let legacyFixture = fixture.deletingLastPathComponent().appending(path: "../../../Fixtures/json/designTime.json")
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
    consumesInput: true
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
  let source = try String(contentsOf: fixture, encoding: .utf8)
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
    content: .unsupported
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
    content: .uiElement(next)
  ))
  guard case let .steps(chain) = sequence.executionSupport else {
    Issue.record("Expected a manual button chain")
    return
  }

  #expect(chain.count == 2)
  #expect(!sequence.executionSupport.supportsKeyboardActivation)

  let nested = fixture.deletingLastPathComponent().appending(path: "SavedNestedWorkflow.json")
  var file = try #require(ConfigurationReader.load(from: nested).file)
  file.configurations[0].groups[0].workflows[1].commands = button.commands
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["child"])
}
