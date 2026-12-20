import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct ServiceEditorWorkflowTests {
  @Test
  func `editor runs require the active default file, exact saved revision and activation approval`() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    defer { try? FileManager.default.removeItem(at: home) }
    try location.prepareForObservation()
    let override = try ConfigurationLocation.resolve(in: ["--configuration", location.url.path])
    let fixture = URL(filePath: #filePath)
      .deletingLastPathComponent()
      .appending(path: "../../../Scripts/Fixtures/LegacyRepeatLastWorkflow.json")
    let pending = try await ConfigurationWriter.prepareLegacyImport(from: fixture).document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let empty = try await ConfigurationWriter.prepareEdit(in: approved) { file in
      file.configurations[0].groups[0].workflows[1].commands = []
    }.document
    let runner = ServiceRunner(openEditor: { Issue.record("Unexpected Editor launch") })
    defer { runner.stop() }

    try pending.source.write(to: location.url, options: .atomic)
    runner.loadConfiguration(pending)
    await #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
      try await runner.run("open", editorSnapshot: (location, location.snapshotDigest(for: pending.source)))
    }

    try approved.source.write(to: location.url, options: .atomic)
    let digest = location.snapshotDigest(for: approved.source)
    await #expect(throws: ServiceIPC.Failure.configurationMismatch) {
      try await runner.run("open", editorSnapshot: (location, digest))
    }
    runner.loadConfiguration(approved)
    await #expect(throws: ServiceIPC.Failure.configurationMismatch) {
      try await runner.run("open", editorSnapshot: (override, digest))
    }
    await #expect(throws: ServiceIPC.Failure.editorWorkflowRequiresExternalContext) {
      try await runner.run("last-app", editorSnapshot: (location, digest))
    }
    await #expect(throws: ServiceIPC.Failure.editorWorkflowRequiresExternalContext) {
      try await runner.run("repeat", editorSnapshot: (location, digest))
    }

    try empty.source.write(to: location.url, options: .atomic)
    await #expect(throws: ServiceIPC.Failure.configurationMismatch) {
      try await runner.run("open", editorSnapshot: (location, digest))
    }
    runner.loadConfiguration(empty)
    let saved = (location, location.snapshotDigest(for: empty.source))
    runner.setWorkflowsEnabled(false)
    await #expect(throws: ServiceIPC.Failure.workflowsPaused) {
      try await runner.run("open", editorSnapshot: saved)
    }
    runner.setWorkflowsEnabled(true)
    #expect(try await runner.run("open", editorSnapshot: saved) == .noOp)
  }
}
