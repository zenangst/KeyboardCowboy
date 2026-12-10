import Commands
import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
@Test func applicationActivationWithoutDocumentHasNoRule() {
  #expect(ApplicationActivation.rule(in: nil) == nil)
}

@MainActor
@Test func applicationActivationPendingReviewHasNoRule() throws {
  let document = try applicationActivationDocument(requiresActivationReview: true)
  #expect(ApplicationActivation.rule(in: document) == nil)
}

@MainActor
@Test func applicationActivationApprovedRouteHasOnlyFrontMostContext() throws {
  let document = try applicationActivationDocument(requiresActivationReview: false)
  let rule = try #require(ApplicationActivation.rule(in: document))

  #expect(rule.workflowID == "window-stack")
  #expect(rule.bundleIdentifier == "com.example.fixture")
  #expect(rule.contexts == [.frontMost])
}

@MainActor
@Test(arguments: [Command.WindowFocus.Kind.moveFocusToNextWindow, .moveFocusToPreviousWindow])
func `saved stage focus rejects nonmanual runs`(_ kind: Command.WindowFocus.Kind) async throws {
  var file = try #require(applicationActivationDocument(requiresActivationReview: false).file)
  try file.setWindowFocus(at: .init(configurationID: "fixture", groupID: "focus", workflowID: "window-stack"),
                          commandID: "stack-command", kind: kind)
  file.requiresActivationReview = false
  let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
  defer { runner.stop() }
  try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
  let origins: [WorkflowRuntime.Origin] = [
    .keyboardTrigger(processIdentifier: -1),
    .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
  ]
  for origin in origins {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("window-stack", origin: origin) }
  }
}

private func applicationActivationDocument(requiresActivationReview: Bool) throws -> ConfigurationDocument {
  let fixture = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "Scripts/Fixtures/SavedWindowFocusWorkflow.json")
  var file = try #require(ConfigurationReader.load(from: fixture).file)
  file.requiresActivationReview = requiresActivationReview
  file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  return try ConfigurationReader.parse(JSONEncoder().encode(file))
}
