import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

private func importManualActions() async throws -> ConfigurationDocument {
  let fixture = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../../Scripts/Fixtures/LegacyManualActions.json")
    .standardizedFileURL
  return try await ConfigurationWriter.prepareLegacyImport(from: fixture).document
}

@MainActor
@Test(arguments: ["saved-mouse", "saved-menu", "saved-last-app", "saved-ui-element"])
func `saved manual actions reject unapproved and nonmanual runs`(id: String) async throws {
  let pending = try await importManualActions()
  let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
  runner.loadConfiguration(pending)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
    try await runner.run(id)
  }
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  runner.loadConfiguration(approved)
  let origins: [WorkflowRuntime.Origin] = [
    .keyboardTrigger(processIdentifier: 1),
    .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
  ]
  for origin in origins {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run(id, origin: origin)
    }
  }
}

@MainActor
@Test func `saved last application has no effect without history`() async throws {
  let pending = try await importManualActions()
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
  runner.loadConfiguration(approved)
  // Leave the history monitor stopped so there cannot be a predecessor to activate.
  #expect(try await runner.run("saved-last-app") == .noOp)
}
