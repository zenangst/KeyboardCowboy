import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

private let dockFixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .appending(path: "../../../Scripts/Fixtures/LegacyDockActions.json")
  .standardizedFileURL

@Test(arguments: [false, true])
@MainActor
func `approved saved Dock actions dispatch exact System effects in order`(fails: Bool) async throws {
  enum EffectError: Error { case unavailable }

  var dispatched: [String] = []
  let runner = ServiceRunner(runSavedSystemAction: { action, applications in
    #expect(applications.isEmpty)
    dispatched.append(action.rawValue)
    if fails, action == .missionControl { throw EffectError.unavailable }

    return .invoked
  }, openEditor: { Issue.record("Unexpected editor launch") })
  defer { runner.stop() }

  let pending = try await ConfigurationWriter.prepareLegacyImport(from: dockFixture).document
  runner.loadConfiguration(pending)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("saved-dock") }

  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  let workflow = try #require(try approved.file?.workflowForRun("saved-dock"))
  #expect(workflow.commands.allSatisfy { $0.kind == "systemCommand" && $0.legacyPayload == nil })
  runner.loadConfiguration(approved)
  let origins: [WorkflowRuntime.Origin] = [
    .keyboardTrigger(processIdentifier: 1),
    .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
  ]
  for origin in origins {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("saved-dock", origin: origin) }
  }
  #expect(dispatched.isEmpty)

  if fails {
    await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run("saved-dock") }
    #expect(dispatched == ["applicationWindows", "missionControl"])
  } else {
    #expect(try await runner.run("saved-dock") == .succeeded)
    #expect(dispatched == ["applicationWindows", "missionControl", "showDesktop"])
  }
}
