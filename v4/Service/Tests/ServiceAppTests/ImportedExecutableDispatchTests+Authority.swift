import Carbon
@testable import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

extension ImportedExecutableDispatchTests {
  @Test func `protected executable needs a current native keyboard receipt and recipient`() async throws {
    let fixture = try await Fixture(chords: [("h", kVK_ANSI_H)], scenario: .plain, native: true, protected: true)
    defer { fixture.remove() }
    let runner = fixture.runner()
    defer { runner.stop() }
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: fixture.app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("h", origin: origin, matchedApplication: fixture.app)
    }
    let receipt = try #require(try fixture.approve()["h"])
    let stored = try Data(contentsOf: InlineShellApproval.keyboardApprovalURL(at: fixture.location))
    #expect(try InlineShellApproval.grants(from: stored).first?.policy.hasPrefix("schema-2/") == true)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("h", keyboardShell: (fixture.location, receipt))
    }
    let other = RepeatTestApplication()
    #expect(try await fixture.run("h", on: runner, review: receipt, app: other) == .noOp)
    #expect(fixture.recorder.effects.isEmpty)
    #expect(try await fixture.run("h", on: runner, review: receipt, app: fixture.app) == .succeeded)

    var pending = try #require(fixture.document.file)
    pending.requiresActivationReview = true
    let document = try ConfigurationReader.parse(pending.encoded())
    try document.source.write(to: fixture.location.url, options: .atomic)
    runner.loadConfiguration(document)
    await #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
      try await fixture.run("h", on: runner, review: receipt, app: fixture.app)
    }
    let edited = try await ConfigurationWriter.prepareEdit(in: fixture.document) {
      try $0.editWorkflow(at: .init(configurationID: "c", groupID: "focus", workflowID: "h")) {
        $0.name = "New revision"
      }
    }.document
    try edited.source.write(to: fixture.location.url, options: .atomic)
    runner.loadConfiguration(edited)
    await #expect(throws: ServiceIPC.Failure.self) {
      try await fixture.run("h", on: runner, review: receipt, app: fixture.app)
    }
    #expect(fixture.recorder.effects == [fixture.path("h")])
  }
}
