import Configuration
import Foundation
import Testing

private let fixture = URL(filePath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .appending(path: "Scripts/Fixtures/LegacyWorkspaceWorkflows.json")

@Test func staticLegacyWorkspaceRoundTripsAsAManualStep() async throws {
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: fixture)
  var file = try #require(preview.document.file)
  #expect(file.requiresActivationReview)
  file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 12, modifiers: [.control])
  file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.trigger"
  file.configurations[0].groups[0].workflows[1].keyboardActivation = .init(keyCode: 13, modifiers: [.control])
  let workflow = file.configurations[0].groups[0].workflows[0]
  let previous = file.configurations[0].groups[0].workflows[1]
  guard case .steps(let steps) = file.executionSupport(for: workflow), steps.count == 1,
        case .workspace(let workspace, let metadata) = steps[0] else {
    Issue.record("Expected a runnable static Workspace")
    return
  }
  #expect(workspace.id == "static-apps")
  #expect(workspace.applications.map(\.bundleIdentifier) == ["com.apple.calculator", "com.apple.TextEdit", "com.apple.Dictionary"])
  #expect(workspace.applications.map(\.onlyWhenRunning) == [false, true, false])
  #expect(metadata.variableName == "workspace")
  #expect(workflow.commands[0].legacyPayload?.source.contains("onlyWhenRunning") == true)
  guard case .steps(let back) = file.executionSupport(for: previous), back.count == 1,
        case .previousWorkspace(let metadata) = back[0] else {
    Issue.record("Expected imported Previous Workspace")
    return
  }
  #expect(metadata.name == "Previous Workspace")
  #expect(file.activationReview().runnableWorkflows.map(\.id) == [workflow.id, previous.id])
  #expect(file.keyboardActivations().isEmpty && file.applicationActivation() == nil)
}

@Test(arguments: [
  (#""hideOtherApps": false"#, #""hideOtherApps": false, "defaultForDynamicWorkspace": true"#),
  (#""hideOtherApps": false"#, #""hideOtherApps": false, "bundleIdentifiers": []"#),
  (#""onlyWhenRunning""#, #""futureOption""#),
])
func unsupportedWorkspaceOptionsDoNotRun(original: String, replacement: String) throws {
  let source = try String(contentsOf: fixture, encoding: .utf8)
    .replacingOccurrences(of: original, with: replacement)
  let document = try ConfigurationReader.parse(Data(source.utf8))
  let workflow = document.configurations[0].groups[0].workflows[0]
  guard case .unsupported = workflow.executionSupport else {
    Issue.record("Expected unsupported Workspace")
    return
  }
}

@Test func staticWorkspacePreservesTilingAndHideOptions() throws {
  let source = try String(contentsOf: fixture, encoding: .utf8)
    .replacingOccurrences(of: #""hideOtherApps": false"#, with: #""hideOtherApps": true, "tiling": "arrangeQuarters""#)
  let document = try ConfigurationReader.parse(Data(source.utf8))
  let workflow = document.configurations[0].groups[0].workflows[0]
  guard case .steps(let steps) = workflow.executionSupport, steps.count == 1,
        case .workspace(let workspace, _) = steps[0] else {
    Issue.record("Expected a runnable Workspace with layout and hiding")
    return
  }
  #expect(workspace.tiling == .arrangeQuarters && workspace.hideOtherApps)
}
