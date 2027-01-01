import Carbon
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct OfflineExecutableReceiptTests {
  @Test func `native executable dispatch requires a current on-disk keyboard receipt`() async throws {
    let fixture = try await ImportedExecutableDispatchTests.Fixture(chords: [("l", kVK_ANSI_L)], scenario: .plain)
    defer { fixture.remove() }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let publication = try await ConfigurationWriter.NativePublication(upgrading: fixture.location.url, layout: layout)
    let pending = publication.document
    let reviewed = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let runner = fixture.runner()
    defer { runner.stop() }
    let keyboard = fixture.keyboard()
    defer { keyboard.stop() }

    try align(pending, fixture: fixture, runner: runner)
    install(keyboard, fixture: fixture, document: pending)
    #expect(keyboard.importedExecutableIDs.isEmpty)
    await #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
      try await attemptWithoutReceipt(fixture, runner: runner)
    }

    try align(reviewed, fixture: fixture, runner: runner)
    let file = try #require(reviewed.file)
    let command = try #require(file.workflowForRun("l").commands.first?.id)
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "focus", workflowID: "l")
    let proposal = try #require(InlineShellApproval.keyboardReview(
      in: reviewed, at: fixture.location, workflow: address, commandID: command,
    ))
    let manual = try #require(InlineShellApproval.review(
      in: reviewed, at: fixture.location, workflow: address, commandID: command,
    ))
    for receipt in [nil, manual] {
      if let receipt { try InlineShellApproval.approve(receipt, at: fixture.location) }
      install(keyboard, fixture: fixture, document: reviewed)
      #expect(keyboard.importedExecutableIDs.isEmpty)
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
        try await attemptWithoutReceipt(fixture, runner: runner)
      }
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
        try await fixture.run("l", on: runner, review: receipt ?? proposal, app: fixture.app)
      }
    }
    #expect(fixture.recorder.effects.isEmpty)
    try await checkKeyboardReceipt(proposal, reviewed: reviewed, fixture: fixture, runner: runner, keyboard: keyboard)
  }

  private func checkKeyboardReceipt(
    _ proposal: InlineShellApproval.Review, reviewed: ConfigurationDocument,
    fixture: ImportedExecutableDispatchTests.Fixture, runner: ServiceRunner, keyboard: KeyboardActivation,
  ) async throws {
    try InlineShellApproval.approve(proposal, at: fixture.location)
    let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: reviewed, at: fixture.location)["l"])
    install(keyboard, fixture: fixture, document: reviewed)
    #expect(keyboard.importedExecutableIDs == ["l"])
    #expect(try await fixture.run("l", on: runner, review: receipt, app: fixture.app) == .succeeded)

    try InlineShellApproval.revoke(receipt, at: fixture.location)
    install(keyboard, fixture: fixture, document: reviewed)
    #expect(keyboard.importedExecutableIDs.isEmpty)
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await fixture.run("l", on: runner, review: receipt, app: fixture.app)
    }

    try InlineShellApproval.approve(proposal, at: fixture.location)
    let renewed = try #require(InlineShellApproval.approvedKeyboardReviews(in: reviewed, at: fixture.location)["l"])
    let changed = try ConfigurationReader.parse(reviewed.source + Data("\n".utf8))
    try align(changed, fixture: fixture, runner: runner)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await fixture.run("l", on: runner, review: renewed, app: fixture.app)
    }
    #expect(fixture.recorder.effects == [fixture.path("l")])
  }

  private func align(
    _ document: ConfigurationDocument, fixture: ImportedExecutableDispatchTests.Fixture, runner: ServiceRunner,
  ) throws {
    try document.source.write(to: fixture.location.url, options: .atomic)
    let loaded = try ConfigurationReader.load(from: fixture.location.url)
    try #require(loaded.source == document.source && loaded.file != nil)
    runner.loadConfiguration(loaded)
  }

  private func install(
    _ keyboard: KeyboardActivation, fixture: ImportedExecutableDispatchTests.Fixture, document: ConfigurationDocument,
  ) {
    keyboard.replace(
      from: document, activeModeID: nil, shellLocation: fixture.location, canRunShell: { true },
      runShell: { _, _, _, _ in Issue.record("Unexpected tap dispatch") },
      pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected ordinary dispatch") },
    )
  }

  private func attemptWithoutReceipt(
    _ fixture: ImportedExecutableDispatchTests.Fixture, runner: ServiceRunner,
  ) async throws -> ServiceIPC.RunOutcome {
    try await runner.run("l", origin: .keyboardTrigger(processIdentifier: fixture.app.processIdentifier),
                         matchedApplication: fixture.app)
  }
}
