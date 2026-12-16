import AppKit
import Configuration
import KeyCodeSystem
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
@Test func `reviewed scoped button shortcut presses only its captured window`() async throws {
  let app = try #require(NSWorkspace.shared.runningApplications.first {
    $0.launchDate != nil && !$0.isTerminated && $0.processIdentifier != getpid() && $0.bundleIdentifier != nil
  })
  let button = #"{"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},"properties":["identifier"],"value":"fixture-button"}],"meta":{"id":"press","name":"Press","enabled":true}}}"#
  let bundle = try #require(app.bundleIdentifier)
  let source = #"[{"id":"c","name":"C","groups":[{"id":"g","name":"G","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"workflows":[{"id":"w","name":"W","commands":[\#(button)],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"o","modifiers":["$"]}]}}}]}]}]"#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let pending = try await ConfigurationWriter.prepareEdit(in: draft) {
    try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
  }.document
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  let windowID: CGWindowID = 42
  let launchDate = try #require(app.launchDate)
  var presses = 0
  let runner = ServiceRunner(
    frontmostApplication: { app },
    hasAccessibility: { true },
    focusedButtonWindow: { target in
      .init(id: windowID, pid: target.processIdentifier, launchDate: launchDate)
    },
    pressButton: { _, target, expected in
      #expect(target == app)
      #expect(expected == windowID)
      presses += 1
      return true
    },
    openEditor: { Issue.record("Unexpected editor launch") },
  )
  runner.loadConfiguration(approved)
  defer { runner.stop() }
  await #expect(throws: ServiceIPC.Failure.workflowFailed) {
    try await runner.run(
      "w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app, matchedWindowID: windowID + 1,
    )
  }
  #expect(presses == 0)
  #expect(try await runner.run(
    "w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
    matchedApplication: app, matchedWindowID: windowID,
  ) == .succeeded)
  #expect(presses == 1)
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run(
      "w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    )
  }
  #expect(presses == 1)
}
