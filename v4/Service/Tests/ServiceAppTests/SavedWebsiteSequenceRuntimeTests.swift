#if DEBUG
import AppKit
@testable import Configuration
import KeyCodeSystem
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
extension SavedWebsiteSequenceReviewTests {
  @Test(arguments: ["success", "host denied", "open failed", "cancelled"])
  // swiftlint:disable:next cyclomatic_complexity function_body_length
  func `saved application script runs in order after consent preflight`(scenario: String) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let githubURL = home.appendingPathComponent("GitHub.app")
    try writeWebApp(at: githubURL, uuid: "608D3B8D-F402-4CAD-B3D0-0F9C705DD735")
    let justWatchURL = home.appendingPathComponent("Just Watch.app")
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
    let hostURL = home.appendingPathComponent("Safari.app")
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
    let host = ModeLaunchHost(
      registrations: { id in
        switch id {
        case "com.apple.Safari.WebApp.608D3B8D-F402-4CAD-B3D0-0F9C705DD735":
          [.init(url: githubURL, info: webInfo, executable: nil)]
        case "com.apple.Safari.WebApp.566E2A17-FBDD-4F91-9BB0-7E1576DB2BFA":
          [.init(url: justWatchURL, info: justWatchInfo, executable: nil)]
        case "com.apple.Safari.WebApp":
          [.init(url: hostURL, info: hostInfo, executable: hostExecutable)]
        default: []
        }
      },
      running: { _ in [] },
      tap: { _, _, _ in },
      open: { _, _, _ in nil },
    )
    #expect(
      currentWorkflow.commands.allSatisfy { $0.importedApplicationIsAvailable(registrations: host.registrations) },
    )
    var events: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      appleScriptConsent: { scenario != "host denied" },
      makeScriptDispatcher: {
        var routes = MixedScriptTests.fakeRoutes()
        routes.appleScriptInline = { _, _ in events.append("script"); return "fixture" }
        return .init(routes: routes)
      },
      runApplication: { action, bundle, modifiers in
        #expect(action == .open)
        #expect(bundle == "com.apple.Safari.WebApp.608D3B8D-F402-4CAD-B3D0-0F9C705DD735")
        #expect(modifiers == [.onlyIfNotRunning])
        events.append("open:\(bundle)")
        if scenario == "open failed" { throw CocoaError(.coderInvalidValue) }
        if scenario == "cancelled" { withUnsafeCurrentTask { $0?.cancel() } }
        return true
      },
      modeHost: host,
      openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    switch scenario {
    case "success":
      #expect(try await runner.run(
        "github-app-script",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        keyboardShell: (location, receipt),
      ) == .succeeded)
      #expect(events == ["open:com.apple.Safari.WebApp.608D3B8D-F402-4CAD-B3D0-0F9C705DD735", "script"])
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
      #expect(events == ["open:com.apple.Safari.WebApp.608D3B8D-F402-4CAD-B3D0-0F9C705DD735"])
    case "cancelled":
      await #expect(throws: ServiceIPC.Failure.workflowFailed) {
        try await runner.run(
          "github-app-script",
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          keyboardShell: (location, receipt),
        )
      }
      #expect(events == ["open:com.apple.Safari.WebApp.608D3B8D-F402-4CAD-B3D0-0F9C705DD735"])
    default: Issue.record("Unexpected scenario \(scenario)")
    }
  }
}
#endif
