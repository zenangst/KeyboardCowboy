import Configuration
import Foundation
import Testing

private let fixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .appending(path: "../../../Scripts/Fixtures/LegacyManualActions.json")
  .standardizedFileURL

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
        case let .activateLastApplication(lastApp) = appSteps.first
  else {
    Issue.record("Expected round-tripped Mouse, Menu Bar, and Activate Last Application steps")
    return
  }

  #expect(mouseSteps.count == 1 && menuSteps.count == 1 && appSteps.count == 1)
  #expect(click.kind == .click(.focused(.center)))
  #expect(click.meta.variableName == "clicked")
  #expect(menu.application?.bundleIdentifier == "com.example.fixture")
  #expect(menu.tokens == [.menuItem(name: "File"), .menuItems(name: "New Window", fallbackName: "New")])
  #expect(lastApp.id == "last-app" && lastApp.delay == 10)
  #expect(workflows.allSatisfy { $0.commands[0].legacyPayload != nil })

  for index in workflows.indices {
    file.configurations[0].groups[0].workflows[index].applicationActivationBundleID = "com.example.fixture"
    file.configurations[0].groups[0].workflows[index].keyboardActivation = .init(
      keyCode: UInt16(index), modifiers: [.control], consumesInput: true,
    )
  }
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["saved-mouse", "saved-menu", "saved-last-app"])
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardActivations().isEmpty)
}

@Test(arguments: [
  ("saved-mouse", #""click""#, #""rightClick""#),
  ("saved-mouse", #""click""#, #""doubleClick""#),
  ("saved-mouse", #""center": {}"#, #""custom": {"x": 50, "y": 50}"#),
  ("saved-menu", #""New Window""#, #"" ""#),
  ("saved-menu", #""com.example.fixture""#, #""*.*.current""#),
  ("saved-last-app", #""activateLastApplication""#, #""missionControl""#),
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
    {"id":"mouse","name":"Double","content":{"mouse":{"_0":{
      "kind":{"doubleClick":{"_0":{"focused":{"_0":{"center":{}}}}}},
      "meta":{"id":"mouse","name":"Double","enabled":true}
    }}}}
    """#,
    #"""
    {"id":"menu","name":"Empty","content":{"menuBar":{"_0":{
      "tokens":[],"meta":{"id":"menu","name":"Empty","enabled":true}
    }}}}
    """#,
    #"""
    {"id":"last-app","name":"Last App","kind":"systemCommand","content":{"unsupported":{}},
      "legacyPayload":"{\"systemCommand\":{\"kind\":\"activateLastApplication\",\"meta\":{\"id\":\"last-app\",\"name\":\"Last App\",\"enabled\":true}}}"}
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
