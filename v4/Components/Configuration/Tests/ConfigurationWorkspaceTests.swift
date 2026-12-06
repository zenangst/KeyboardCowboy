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
  (#""hideOtherApps": false"#, #""hideOtherApps": false, "bundleIdentifiers": ["com.apple.calculator","com.apple.calculator"]"#),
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

@Test func dynamicWorkspaceImportsAndAssignmentRequiresAnEnabledUniqueTarget() async throws {
  let legacy = fixture.deletingLastPathComponent().appending(path: "LegacyDynamicWorkspaceWorkflows.json")
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
  var file = try #require(preview.document.file)
  let workflows = file.configurations[0].groups[0].workflows
  guard case .steps(let activation) = file.executionSupport(for: workflows[0]), activation.count == 1,
        case .workspace(let workspace, _) = activation[0], workspace.applications.isEmpty,
        case .steps(let assignment) = file.executionSupport(for: workflows[1]), assignment.count == 1,
        case .assignWorkspace(let id, _) = assignment[0] else {
    Issue.record("Expected a dynamic Workspace and a manual assignment targeting it")
    return
  }
  #expect(id == workspace.id)
  #expect(file.activationReview().runnableWorkflows.map(\.id) == [
    "dynamic-workspace", "assign-app", "move-app", "moved-workspace",
  ])

  file.configurations[0].groups[0].workflows.append(workflows[0])
  guard case .unsupported = file.executionSupport(for: workflows[1]) else {
    Issue.record("Expected duplicate Workspace IDs to reject assignment")
    return
  }
  file.configurations[0].groups[0].workflows = [workflows[1]]
  guard case .unsupported = file.executionSupport(for: workflows[1]) else {
    Issue.record("Expected a missing Workspace ID to reject assignment")
    return
  }
}

@Test func workspaceMovePreservesItsEmbeddedDestinationAndStaysManual() async throws {
  let legacy = fixture.deletingLastPathComponent().appending(path: "LegacyDynamicWorkspaceWorkflows.json")
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
  var file = try #require(preview.document.file)
  file.configurations[0].groups[0].workflows[2].keyboardActivation = .init(keyCode: 13, modifiers: [.control])
  file.configurations[0].groups[0].workflows[2].applicationActivationBundleID = "com.example.trigger"
  let workflow = file.configurations[0].groups[0].workflows[2]
  guard case .steps(let steps) = file.executionSupport(for: workflow), steps.count == 1,
        case .moveWorkspace(let workspace, let metadata) = steps[0] else {
    Issue.record("Expected a manual Workspace move")
    return
  }
  #expect(workspace.id == "moved-apps")
  #expect(workspace.applications.isEmpty)
  #expect(metadata.id == "move-app")
  #expect(file.keyboardActivations().isEmpty && file.applicationActivation() == nil)
}

@Test func automaticWorkspaceDefaultRequiresApprovalAndAnUnambiguousDefinition() async throws {
  let legacy = fixture.deletingLastPathComponent().appending(path: "LegacyDynamicWorkspaceWorkflows.json")
  let source = try String(contentsOf: legacy, encoding: .utf8).replacingOccurrences(
    of: #""id": "assigned-apps", "hideOtherApps": false"#,
    with: #""id": "assigned-apps", "hideOtherApps": false, "defaultForDynamicWorkspace": true, "appToggleModifiers":["~"]"#,
  )
  let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: temporary) }
  try Data(source.utf8).write(to: temporary)
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: temporary)
  var file = try #require(preview.document.file)
  #expect(file.defaultDynamicWorkspace == nil)
  file.requiresActivationReview = false
  #expect(file.defaultDynamicWorkspace?.id == "assigned-apps")
  #expect(file.defaultDynamicWorkspace?.acceptsLaunchAssignments == true)

  let duplicate = file.configurations[0].groups[0].workflows[0]
  file.configurations[0].groups[0].workflows.append(duplicate)
  #expect(file.defaultDynamicWorkspace == nil)
}

private func workspaceToggleFixture() async throws -> ConfigurationFile {
  let legacy = fixture.deletingLastPathComponent().appending(path: "LegacyDynamicWorkspaceWorkflows.json")
  let source = try String(contentsOf: legacy, encoding: .utf8).replacingOccurrences(
    of: #""id": "assigned-apps", "hideOtherApps": false"#,
    with: #""id": "assigned-apps", "hideOtherApps": false, "appToggleModifiers":["~","r~","^","fn","⇪"]"#,
  )
  let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: temporary) }
  try Data(source.utf8).write(to: temporary)
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: temporary)
  return try #require(preview.document.file)
}

@Test func workspaceTogglesRequireAnExplicitV4ChordAndInheritScopeAndMode() async throws {
  var file = try await workspaceToggleFixture()
  #expect(file.activationReview().keyboardActivations.isEmpty)

  file.configurations[0].groups[0].workflows[0].keyboardModeActivation = .init(
    keyCode: 12, modifiers: [.control], bundleIdentifier: "com.example.fixture", modeID: "layout", consumesInput: true,
  )
  let preview = file.activationReview().keyboardActivations
  #expect(preview.count == 2)
  let toggle = try #require(preview.first { $0.movesWorkspace })
  #expect(toggle.workflowID == "dynamic-workspace")
  #expect(toggle.chord.keyCode == 12 && toggle.chord.modifiers == [.control, .option])
  #expect(toggle.chord.bundleIdentifier == "com.example.fixture")
  #expect(toggle.chord.modeID == "layout")
  #expect(toggle.chord.consumesInput != true)
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.keyboardActivations(activeModeID: "layout").count == 2)
}

@Test func workspaceTogglesYieldToExplicitChordsAndSequencePrefixes() async throws {
  var file = try await workspaceToggleFixture()
  let other = fixture.deletingLastPathComponent().appending(path: "SavedWindowFocusWorkflow.json")
  let document = try ConfigurationReader.load(from: other)
  var focus = document.configurations[0].groups[0].workflows[0]
  file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 12, modifiers: [.control])

  focus.keyboardActivation = .init(keyCode: 12, modifiers: [.control, .option], bundleIdentifier: "com.example.focus")
  let index = file.configurations[0].groups[0].workflows.count
  file.configurations[0].groups[0].workflows.append(focus)
  #expect(file.keyboardActivations().map(\.workflowID) == ["dynamic-workspace", focus.id])
  #expect(!file.keyboardActivations().contains { $0.movesWorkspace })

  focus.keyboardActivation = nil
  focus.keyboardSequenceActivation = .init(chords: [
    .init(keyCode: 12, modifiers: [.control, .option]), .init(keyCode: 1, modifiers: [.control, .option]),
  ])
  file.configurations[0].groups[0].workflows[index] = focus
  #expect(file.keyboardSequenceActivations().map(\.workflowID) == [focus.id])
  #expect(file.keyboardActivations().map(\.workflowID) == ["dynamic-workspace"])
  #expect(!file.keyboardActivations().contains { $0.movesWorkspace })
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
