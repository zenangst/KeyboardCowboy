import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

let manualActionsFixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .appending(path: "../../../Scripts/Fixtures/LegacyManualActions.json")
  .standardizedFileURL

@Test(arguments: [true, false])
func `archived exact UI Element becomes manual-only without changing its saved row`(sameEnabled: Bool) async throws {
  let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: path) }
  let payload = #"""
    {"uiElementCommand":{
      "meta":{"id":"button","name":"Select","enabled":true},
      "predicates":[{"id":"predicate","kind":"*","compare":{"equals":{}},"properties":["description"],\#
  "value":"Fixture"}]
    }}
  """#
  let source = #"""
  [{"id":"config","name":"Example","groups":[{"id":"group","name":"Group","workflows":[{
    "id":"workflow","name":"Target","commands":[\#(payload)]
  }]}]}]
  """#
  try Data(source.utf8).write(to: path)
  var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: path).document.file)
  let row = file.configurations[0].groups[0].workflows[0].commands[0]
  file.configurations[0].groups[0].workflows[0].commands[0] = .init(
    id: row.id, name: row.name, isEnabled: sameEnabled, kind: row.kind, content: .unsupported,
    legacyPayload: .init(payload),
  )
  let opaque = try JSONEncoder().encode(file)
  let restored = try ConfigurationReader.parse(opaque)
  let workflow = try #require(restored.configurations.first?.groups.first?.workflows.first)
  #expect(restored.source == opaque)
  #expect(workflow.commands[0].legacyPayload?.source == payload)
  #expect(workflow.commands[0].isEnabled == sameEnabled)
  #expect(restored.file?.keyboardActivations().isEmpty == true)
  let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(opaque, layout: layout)
  let stored = try JSONDecoder().decode(ConfigurationFile.self, from: upgraded)
  let migrated = stored.configurations[0].groups[0].workflows[0].commands[0]
  #expect((migrated.legacyPayload == nil) == sameEnabled)
  #expect(migrated.editableUIElementButton?.predicateID == (sameEnabled ? "predicate" : nil))
  if sameEnabled {
    guard case var .uiElement(expected) = row.content, case let .uiElement(actual) = workflow.commands[0].content else {
      Issue.record("Expected the archived UI Element to be restored")
      return
    }

    #expect(expected.predicateID == "predicate" && row.legacyPayload == nil)
    expected.predicateID = nil
    #expect(actual == expected)
  } else {
    guard case .unsupported = workflow.commands[0].content
    else { Issue.record("Changed enable state must remain opaque"); return }
  }
}

@Test func `legacy manual actions round trip through approval`() async throws {
  #expect(try ConfigurationReader.load(from: manualActionsFixture).file == nil)
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: manualActionsFixture).document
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
  #expect(workflows.filter { $0.commands[0].legacyPayload == nil }.map(\.id) ==
    ["saved-mouse", "saved-menu", "saved-last-app", "saved-ui-element"])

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
    "saved-ui-element",
  ])
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardActivations().isEmpty)
}

@Test(arguments: ["click", "rightClick", "doubleClick"])
func `legacy relative mouse clicks round trip as manual actions`(kind: String) async throws {
  let source = try String(contentsOf: manualActionsFixture, encoding: .utf8)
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
  #expect(workflow.commands.first?.legacyPayload == nil)
  #expect(workflow.commands.first?.editableMouseClick == command)
  #expect(workflow.hasOnlyRepeatableCommands == (kind == "click"))
  #expect(file.activationReview().runnableWorkflows.contains { $0.id == workflow.id })
  #expect(support.editorRunBlocker == .requiresExternalContext)
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardActivations().isEmpty)
}

@Test func `unrepresented mouse options stay archived without enabling the workflow`() async throws {
  let option = #""future": 123456789012345678901234567890"#
  let source = try String(contentsOf: manualActionsFixture, encoding: .utf8)
    .replacingOccurrences(of: #""mouseCommand": {"#, with: #""mouseCommand": {\#(option),"#)
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }

  let pending = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let workflow = pending.configurations[0].groups[0].workflows[0]
  #expect(workflow.commands[0].legacyPayload?.source.contains(option) == true)
  #expect(workflow.commands[0].editableMouseClick == nil)
  #expect(!workflow.executionSupport.isRunnable)
}

@Test(arguments: ["click", "rightClick", "doubleClick"])
func `legacy absolute mouse clicks import as read-only manual actions`(kind: String) async throws {
  let source = try String(contentsOf: manualActionsFixture, encoding: .utf8)
    .replacingOccurrences(of: #""click""#, with: "\"\(kind)\"")
    .replacingOccurrences(of: #""center": {}"#, with: #""custom": {"x": -50, "y": 60}"#)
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
  #expect(row.legacyPayload?.source.contains(#""custom": {"x": -50, "y": 60}"#) == true)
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
  let source = try String(contentsOf: manualActionsFixture, encoding: .utf8).replacingOccurrences(
    of: original,
    with: replacement,
  )
  let document = try ConfigurationReader.parse(Data(source.utf8))
  let workflow = try #require(document.configurations[0].groups[0].workflows.first { $0.id == id })
  guard case .unsupported = workflow.commands[0].content, case .unsupported = workflow.executionSupport else {
    Issue.record("Expected the unsupported variant to prevent execution")
    return
  }
}

@Test func `manual action planning rejects unsupported typed rows and keeps opaque rows inert`() async throws {
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: manualActionsFixture).document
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
