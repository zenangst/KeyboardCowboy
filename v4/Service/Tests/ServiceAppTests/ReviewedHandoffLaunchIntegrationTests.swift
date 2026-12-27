#if DEBUG
import AppKit
import Commands
import Configuration
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
extension ReviewedAppleScriptIntegrationTests {
  @Test(arguments: ["success", "wrong target", "host denied", "first step failed", "cancelled", "secure input"])
  // swiftlint:disable:next function_body_length
  func `handoff launch identity gates ordered AppleScript dispatch`(scenario: String) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    defer { try? FileManager.default.removeItem(at: home) }
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let (document, review) = try await prepareReview(
      scope: "scoped", home: home, location: location, bundle: bundle, excluded: "",
    )
    try InlineShellApproval.approve(review, at: location)
    let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["w"])
    let approval = ApprovedInlineShell(review: receipt, location: location, revision: document.source)
    var events: [String] = []
    var secure = false
    let path = try #require(app.bundleURL?.path)
    let command = Command.Application(
      id: "launch",
      name: "Launch",
      action: .open,
      application: .init(
        bundleIdentifier: scenario == "wrong target" ? "com.example.wrong-target" : bundle,
        bundleName: app.localizedName ?? "Target",
        path: path,
      ),
    )
    let script = Command.Script(
      kind: .appleScript(variant: .regular),
      source: .inline("  fixture only\n"),
      meta: .init(id: "s", name: "Script"),
    )
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      appleScriptConsent: { scenario != "host denied" },
      makeScriptDispatcher: {
        var routes = MixedScriptTests.fakeRoutes()
        routes.appleScriptInline = { _, _ in events.append("script"); return "fixture" }
        return .init(routes: routes)
      },
      secureInput: { secure },
      launchForMenu: { requested in
        events.append("launch:\(requested.application.bundleIdentifier):\(requested.application.path)")
        if scenario == "first step failed" { throw CocoaError(.coderInvalidValue) }
        if scenario == "cancelled" { withUnsafeCurrentTask { $0?.cancel() } }
        if scenario == "secure input" { secure = true }
        return app
      },
      openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    let steps: [WorkflowRuntime.Step<ServiceRunner.Action>] = [
      .init(metadata: command.meta, payload: .launchForHandoff(command)),
      .init(metadata: script.meta, payload: .appleScript(script, approval: approval)),
    ]
    let expectedLaunch = "launch:\(bundle):\(path)"
    switch scenario {
    case "success":
      let result = try await runner.execute(
        steps, id: "w", lane: .concurrent,
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        inlineShellApprovals: [approval], matchedApplication: app,
      )
      #expect(result.outcome == .succeeded)
      #expect(events == [expectedLaunch, "script"])
    case "host denied":
      await #expect(throws: ServiceIPC.Failure.appleScriptHostApprovalRequired) {
        try await runner.execute(
          steps, id: "w", lane: .concurrent,
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          inlineShellApprovals: [approval], matchedApplication: app,
        )
      }
      #expect(events.isEmpty)
    case "wrong target":
      await #expect(throws: ServiceIPC.Failure.workflowFailed) {
        try await runner.execute(
          steps, id: "w", lane: .concurrent,
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          inlineShellApprovals: [approval], matchedApplication: app,
        )
      }
      #expect(events.isEmpty)
    case "first step failed":
      await #expect(throws: ServiceIPC.Failure.workflowFailed) {
        try await runner.execute(
          steps, id: "w", lane: .concurrent,
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          inlineShellApprovals: [approval], matchedApplication: app,
        )
      }
      #expect(events == [expectedLaunch])
    case "cancelled", "secure input":
      await #expect(throws: ServiceIPC.Failure.workflowFailed) {
        try await runner.execute(
          steps, id: "w", lane: .concurrent,
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          inlineShellApprovals: [approval], matchedApplication: app,
        )
      }
      #expect(events == [expectedLaunch])
    default: Issue.record("Unexpected scenario \(scenario)")
    }
  }
}
#endif
