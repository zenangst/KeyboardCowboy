import Configuration
import Foundation
@testable import ServiceApp
import Testing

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
