#if DEBUG
import AppKit
@testable import Configuration
import KeyCodeSystem
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
extension SavedWebsiteSequenceReviewTests {
  @Test(arguments: [
    "success", "already running", "host denied", "open failed", "cancelled", "secure input",
    "registration drift", "executable drift", "running replacement", "before script",
    "launched replaced", "pid reused", "missing receipt",
  ])
  // swiftlint:disable:next cyclomatic_complexity function_body_length
  func `saved application script runs in order after consent preflight`(scenario: String) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let githubURL = home.appending(path: "GitHub.app", directoryHint: .isDirectory)
    try writeWebApp(at: githubURL, uuid: "608D3B8D-F402-4CAD-B3D0-0F9C705DD735")
    let justWatchURL = home.appending(path: "Just Watch.app", directoryHint: .isDirectory)
    try writeWebApp(at: justWatchURL, uuid: "566E2A17-FBDD-4F91-9BB0-7E1576DB2BFA")
    var file = try await importedWebsiteFile(
      at: home.appendingPathComponent("legacy.json"),
      githubAppPath: githubURL.path,
      justWatchAppPath: justWatchURL.path,
    )
    try file.importOriginalKeyboardTriggers(in: "websites", layout: layout)
    let document = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(file.encoded()))
      .document
    try document.source.write(to: location.url)
    let address = ConfigurationWriter.WorkflowAddress(
      configurationID: "config", groupID: "websites", workflowID: "github-app-script",
    )
    let currentWorkflow = try #require(try document.file?.workflow(at: address))
    #expect(currentWorkflow.originalApplicationScript != nil)
    let shellRoutes = document.file?.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    #expect(shellRoutes?["github-app-script"] != nil)
    let review = try #require(InlineShellApproval.keyboardReview(
      in: document, at: location, workflow: address, commandID: "github-script",
    ))
    try InlineShellApproval.approve(review, at: location)
    let receipt = try #require(
      InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["github-app-script"],
    )
    let app = try injectedKeyboardTarget()
    #expect(receipt.authorizesKeyboardCommand(
      "github-script", workflow: "github-app-script", in: document,
    ))
    #expect(receipt.binding?.matchesScope(try #require(app.bundleIdentifier)) == true)
    #expect(currentWorkflow.importedKeyboardRoute == receipt.binding)
    if case let .steps(steps) = document.file?.executionSupport(for: currentWorkflow) {
      #expect(steps.count == 2)
    } else {
      Issue.record("Expected a two-step application/AppleScript workflow")
    }
    #expect(InlineShellApproval.isApproved(receipt, at: location))
    let hostURL = home.appending(path: "Safari.app", directoryHint: .isDirectory)
    let hostExecutable = hostURL.appendingPathComponent("Contents/MacOS/Safari")
    try FileManager.default.createDirectory(
      at: hostExecutable.deletingLastPathComponent(), withIntermediateDirectories: true,
    )
    try Data("fixture executable".utf8).write(to: hostExecutable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hostExecutable.path)
    let justWatchInfo: [String: Any] = [
      "CFBundleIdentifier": "com.apple.Safari.WebApp.566E2A17-FBDD-4F91-9BB0-7E1576DB2BFA",
      "LSTemplateApplication": true,
      "LSTemplateApplicationParameters": [
        "CFBundleIdentifier": "com.apple.Safari.WebApp",
        "TemplateAppUUID": "566E2A17-FBDD-4F91-9BB0-7E1576DB2BFA",
      ],
    ]
    let webInfo: [String: Any] = [
      "CFBundleIdentifier": "com.apple.Safari.WebApp.608D3B8D-F402-4CAD-B3D0-0F9C705DD735",
      "LSTemplateApplication": true,
      "LSTemplateApplicationParameters": [
        "CFBundleIdentifier": "com.apple.Safari.WebApp",
        "TemplateAppUUID": "608D3B8D-F402-4CAD-B3D0-0F9C705DD735",
      ],
    ]
    let hostInfo: [String: Any] = ["CFBundleIdentifier": "com.apple.Safari.WebApp"]
    let webID = "com.apple.Safari.WebApp.608D3B8D-F402-4CAD-B3D0-0F9C705DD735"
    var liveWrapper = githubURL
    var liveExecutable = hostExecutable
    let original = GuardedApplicationLaunch.Process(
      pid: 101, launched: .distantPast, identifier: webID, wrapper: githubURL, executable: hostExecutable,
    )
    var running: [GuardedApplicationLaunch.Process] = ["already running", "running replacement"].contains(scenario)
      ? [original] : []
    var host = ModeLaunchHost(
      registrations: { id in
        switch id {
        case webID:
          [.init(url: liveWrapper, info: webInfo, executable: nil)]
        case "com.apple.Safari.WebApp.566E2A17-FBDD-4F91-9BB0-7E1576DB2BFA":
          [.init(url: justWatchURL, info: justWatchInfo, executable: nil)]
        case "com.apple.Safari.WebApp":
          [.init(url: hostURL, info: hostInfo, executable: liveExecutable)]
        default: []
        }
      },
      running: { _ in running },
      tap: { _, _, _ in },
      open: { _, _, _ in nil },
    )
    #expect(
      currentWorkflow.commands.allSatisfy { $0.importedApplicationIsAvailable(registrations: host.registrations) },
    )
    var events: [String] = []
    var secure = false
    host.openReviewedApplication = { command in
      #expect(command.action == .open)
      #expect(command.application.bundleIdentifier == webID)
      #expect(command.application.path == githubURL.path)
      #expect(command.modifiers == [.onlyIfNotRunning])
      events.append("exact open")
      if scenario == "open failed" { throw CocoaError(.coderInvalidValue) }
      if scenario == "cancelled" { withUnsafeCurrentTask { $0?.cancel() } }
      if scenario == "secure input" { secure = true }
      if scenario == "registration drift" { liveWrapper = home.appendingPathComponent("Other.app") }
      if scenario == "executable drift" {
        liveExecutable = hostExecutable.deletingLastPathComponent().appendingPathComponent("Other")
      }
      running = [.init(
        pid: ["running replacement", "launched replaced"].contains(scenario) ? 102 : 101,
        launched: scenario == "pid reused" ? .distantFuture : .distantPast, identifier: webID,
        wrapper: liveWrapper, executable: liveExecutable,
      )]
      return .init(
        changed: !["already running", "running replacement"].contains(scenario),
        process: scenario == "missing receipt" ? nil : original,
      )
    }
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      appleScriptConsent: { scenario != "host denied" },
      makeScriptDispatcher: {
        if scenario == "before script" { running = [] }
        var routes = MixedScriptTests.fakeRoutes()
        routes.appleScriptInline = { _, _ in events.append("script"); return "fixture" }
        return .init(routes: routes)
      },
      runApplication: { _, _, _ in
        Issue.record("Reviewed handoff dropped the saved URL")
        return false
      },
      secureInput: { secure },
      modeHost: host,
      openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    switch scenario {
    case "success", "already running":
      #expect(try await runner.run(
        "github-app-script",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        keyboardShell: (location, receipt),
      ) == .succeeded)
      #expect(events == ["exact open", "script"])
    case "host denied":
      await #expect(throws: ServiceIPC.Failure.appleScriptHostApprovalRequired) {
        try await runner.run(
          "github-app-script",
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          keyboardShell: (location, receipt),
        )
      }
      #expect(events.isEmpty)
    case "open failed":
      await #expect(throws: ServiceIPC.Failure.workflowFailed) {
        try await runner.run(
          "github-app-script",
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          keyboardShell: (location, receipt),
        )
      }
      #expect(events == ["exact open"])
    case "cancelled", "secure input", "registration drift", "executable drift", "running replacement", "before script",
         "launched replaced", "pid reused", "missing receipt":
      await #expect(throws: ServiceIPC.Failure.workflowFailed) {
        try await runner.run(
          "github-app-script",
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          keyboardShell: (location, receipt),
        )
      }
      #expect(events == ["exact open"])
    default: Issue.record("Unexpected scenario \(scenario)")
    }
  }
}
#endif
