import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
@Test func `saved absolute mouse clicks require approval and manual origin`() async throws {
  // The coordinate also fails the AX precision guard if a run gate regresses.
  let source = #"""
  [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"mouse","name":"Mouse","commands":[{"mouseCommand":{
      "kind":{"click":{"_0":{"focused":{"_0":{"custom":{"x":16777212,"y":-20}}}}}},
      "meta":{"id":"click","name":"Click","enabled":true}
    }}]}
  ]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }

  let pending = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
  runner.loadConfiguration(pending)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
    try await runner.run("mouse")
  }

  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  runner.loadConfiguration(approved)
  let origins: [WorkflowRuntime.Origin] = [
    .keyboardTrigger(processIdentifier: 1),
    .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
  ]
  for origin in origins {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("mouse", origin: origin)
    }
  }
}
