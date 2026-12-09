import Configuration
import Foundation
import Testing

private let dockFixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .appending(path: "../../../Scripts/Fixtures/LegacyDockActions.json")
  .standardizedFileURL

@Test func `legacy Dock actions retain metadata and plan only manual runs after approval`() async throws {
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: dockFixture).document
  let pendingFile = try #require(pending.file)
  #expect(throws: ConfigurationFile.RunBlocker.pendingReview) { try pendingFile.workflowForRun("saved-dock") }
  #expect(pendingFile.activationReview().runnableWorkflows.map(\.id) == ["saved-dock"])
  #expect(pendingFile.activationReview().legacyTriggerWorkflows.map(\.id) == ["saved-dock"])

  let approval = try await ConfigurationWriter.prepareActivationApproval(in: pending)
  var file = try #require(ConfigurationReader.parse(approval.document.source).file)
  file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 12, modifiers: [.control])
  let workflow = try file.workflowForRun("saved-dock")
  let support = file.executionSupport(for: workflow)
  guard case let .steps(steps) = support else {
    Issue.record("Expected a manual execution plan")
    return
  }

  let actions = steps.compactMap { step -> ConfigurationDocument.CommandRow.DockAction? in
    if case let .dock(action, _) = step { return action }
    return nil
  }
  #expect(steps.count == 3)
  #expect(actions == [.applicationWindows, .missionControl, .showDesktop])
  guard case let .dock(_, metadata) = steps.first else {
    Issue.record("Expected saved Application Windows metadata")
    return
  }

  #expect(metadata.id == "app-windows" && metadata.name == "App Windows" && metadata.isEnabled)
  #expect(metadata.delay == 1 && metadata.variableName == "dockName")
  #expect(workflow.commands.allSatisfy { $0.kind == "systemCommand" && $0.legacyPayload != nil })
  #expect(workflow.commands.first?.legacyPayload?.source ==
    #"{"systemCommand":{"kind":"applicationWindows","meta":{"id":"app-windows","name":"App Windows","enabled":true,"delay":1,"variableName":"dockName"}}}"#)
  #expect(workflow.commands.last?.isEffectivelyEnabled == false)
  #expect(!workflow.hasOnlyRepeatableCommands)
  #expect(!support.supportsKeyboardActivation)
  #expect(support.editorRunBlocker == .requiresExternalContext)
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardActivations().isEmpty)

  file.configurations[0].groups[0].workflows[0].keyboardActivation = nil
  file.configurations[0].groups[0].workflows[0].keyboardSequenceActivation = .init(chords: [
    .init(keyCode: 12, modifiers: [.control]),
    .init(keyCode: 1, modifiers: []),
  ])
  #expect(file.keyboardSequenceActivations().isEmpty)
}

@Test(arguments: [
  (#""applicationWindows""#, #""hideAllApps""#),
  (#""applicationWindows""#, #"{"applicationWindows":{}}"#),
  (#""kind":"applicationWindows""#, #""kind":"applicationWindows","extra":true"#),
  (#""delay":1"#, #""delay":1,"extra":true"#),
  (#""delay":1"#, #""delay":"1""#),
  (#""delay":1"#, #""delay":-1"#),
  (#""delay":1"#, #""notification":"unknown""#),
  (#""delay":1"#, #""notification":"capsule""#),
])
func `legacy Dock action planning fails closed on unsupported payloads`(original: String, replacement: String) throws {
  let source = try String(contentsOf: dockFixture, encoding: .utf8).replacingOccurrences(of: original, with: replacement)
  let document = try ConfigurationReader.parse(Data(source.utf8))
  let workflow = document.configurations[0].groups[0].workflows[0]
  #expect(workflow.executionSupport.editorRunBlocker == .unsupported)
}
