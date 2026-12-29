import AppKit
import Configuration
import Foundation
import os
@testable import ServiceApp
import ServiceIPC
import Testing

extension ServiceInlineShellTests {
  @Test(arguments: [false, true])
  func `an admitted manual run cannot adopt a replacement receipt`(replaceDuringLaunch: Bool) async throws {
    let fixture = try await Fixture()
    let address = Fixture.childAddress
    let review = try await fixture.installLiteralShell(at: address)
    let location = fixture.location
    try InlineShellApproval.setApproval(
      true, for: review, at: location, expectedStoreRevision: nil, followsEditorEdits: true,
    )
    let launches = OSAllocatedUnfairLock(initialState: [String]())
    var preparations = 0
    let runner = ServiceRunner(makeScriptDispatcher: {
      preparations += 1
      let first = preparations == 1
      if first, !replaceDuringLaunch {
        #expect(throws: Never.self) { try Self.replaceReceipt(review, at: location) }
      }
      return Self.shellDispatcher { source in
        launches.withLock { $0.append(source) }
        if first, replaceDuringLaunch { try Self.replaceReceipt(review, at: location) }
        return "stale output"
      }
    }, openEditor: { Issue.record("Unexpected Editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)

    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("child", cliLocation: location)
    }
    #expect(launches.withLock { $0 } == (replaceDuringLaunch ? [review.source] : []))
    #expect(try await runner.run("child", cliLocation: location) == .succeeded)
    #expect(launches.withLock { $0 } == (replaceDuringLaunch ? [review.source, review.source] : [review.source]))
  }

  @Test func `an armed keyboard review cannot run a renewed document or a replacement receipt`() async throws {
    let app = try injectedKeyboardTarget()
    let fixture = try await Fixture(keyboard: true)
    let location = fixture.location
    let address = Fixture.childAddress
    let manual = try await fixture.installLiteralShell(at: address)
    let keyboard = try #require(InlineShellApproval.keyboardReview(
      in: fixture.document, at: location, workflow: address, commandID: manual.commandID,
    ))
    try InlineShellApproval.setApproval(
      true, for: keyboard, at: location, expectedStoreRevision: nil, followsEditorEdits: true,
    )
    let armed = try #require(InlineShellApproval.approvedKeyboardReviews(in: fixture.document, at: location)["child"])
    let launches = OSAllocatedUnfairLock(initialState: [String]())
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      makeScriptDispatcher: { Self.shellDispatcher { source in launches.withLock { $0.append(source) }; return nil } },
      secureInput: { false },
      openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)

    let after = try await fixture.renewKeyboardReceipt(for: keyboard)
    await #expect(throws: ServiceIPC.Failure.staleConfiguration) {
      try await Self.runKeyboard(runner, review: armed, app: app, at: location)
    }
    runner.loadConfiguration(after)
    #expect(launches.withLock { $0.isEmpty })
    let renewed = try #require(InlineShellApproval.approvedKeyboardReviews(in: after, at: location)["child"])
    try Self.replaceReceipt(renewed, at: location)
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await Self.runKeyboard(runner, review: renewed, app: app, at: location)
    }
    #expect(launches.withLock { $0.isEmpty })
    let fresh = try #require(InlineShellApproval.approvedKeyboardReviews(in: after, at: location)["child"])
    #expect(try await Self.runKeyboard(runner, review: fresh, app: app, at: location) == .succeeded)
    #expect(launches.withLock { $0 } == ["printf renewed"])
  }

  private nonisolated static func replaceReceipt(
    _ review: InlineShellApproval.Review, at location: ConfigurationLocation,
  ) throws {
    try InlineShellApproval.revoke(review, at: location)
    try InlineShellApproval.approve(review, at: location)
  }

  private static func runKeyboard(
    _ runner: ServiceRunner, review: InlineShellApproval.Review, app: NSRunningApplication,
    at location: ConfigurationLocation,
  ) async throws -> ServiceIPC.RunOutcome {
    try await runner.run(
      "child", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      keyboardShell: (location, review), matchedApplication: app,
    )
  }
}

extension ServiceInlineShellTests.Fixture {
  static let childAddress = ConfigurationWriter.WorkflowAddress(
    configurationID: "config", groupID: "shells", workflowID: "child",
  )

  func installLiteralShell(at address: ConfigurationWriter.WorkflowAddress) async throws -> InlineShellApproval.Review {
    let edit = try await ConfigurationWriter.prepareEdit(in: document) { file in
      try file.removeCommand("disabled", at: address)
      try file.removeCommand("script", at: address)
      try file.appendInlineShell("printf original", at: address)
    }
    try ConfigurationWriter.save(edit, at: location)
    let active = try await ConfigurationWriter.prepareActivationApproval(in: edit.document)
    try ConfigurationWriter.save(active, at: location)
    document = active.document
    let id = try #require(document.file?.workflow(at: address).commands.first?.id)
    return try review("child", commandID: id)
  }

  @MainActor func renewKeyboardReceipt(for review: InlineShellApproval.Review) async throws -> ConfigurationDocument {
    let trust = try InlineShellApproval.editorTrust(in: document, at: location)
    let edit = try await ConfigurationWriter.prepareShellEdit(
      workflow: Self.childAddress, commandID: review.commandID, source: "printf renewed",
      trust: trust, renew: true,
    )
    #expect(edit.renewsKeyboard)
    #expect(try ConfigurationWriter.saveEditorEdit(edit, at: location))
    return edit.document
  }
}
