import AppKit
import Commands
import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

private func importManualActions(uiElementRole: Command.UIElement.Role? = nil) async throws -> ConfigurationDocument {
  let fixture = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../../Scripts/Fixtures/LegacyManualActions.json")
    .standardizedFileURL
  guard let uiElementRole else { return try await ConfigurationWriter.prepareLegacyImport(from: fixture).document }

  var source = try String(contentsOf: fixture, encoding: .utf8)
    .replacingOccurrences(of: #""kind": "button""#, with: "\"kind\": \"\(uiElementRole.rawValue)\"")
  if uiElementRole == .staticText {
    source = source.replacingOccurrences(of: #"["title"]"#, with: #"["value"]"#)
  }
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  return try await ConfigurationWriter.prepareLegacyImport(from: url).document
}

private enum MenuBarRoute: Equatable { case named, original }

@MainActor
@Test(arguments: ["success", "missing", "changedWindow", "unknownWindow"], ["serial", "concurrent"])
func `manual button chains pin one window and stop at the first missed press`(
  scenario: String,
  lane: String
) async throws {
  let app = try #require(NSWorkspace.shared.runningApplications
    .first { $0.launchDate != nil && !$0.isTerminated && $0.processIdentifier != getpid() })
  let launch = try #require(app.launchDate)
  let commands = (1 ... 3)
    .map { index in
      #"""
      {"uiElementCommand":{"meta":{"id":"b\#(index)","name":"Press","enabled":true,"delay":1},"predicates":[{"id":"p",\#
      "kind":"button","compare":{"equals":{}},"properties":["title"],"value":"Button \#(index)"}]}}
      """#
    }
    .joined(separator: ",")
  let source = #"""
  [{"id":"c","name":"C","groups":[{"id":"g","name":"G","workflows":[{"id":"chain","name":"Chain",\#
  "execution":"\#(lane)","commands":[\#(commands)]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  var captures = 0
  var focused: CGWindowID = 11
  var pressed: [String] = []
  let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, focusedButtonWindow: { target in
    captures += 1
    return scenario == "unknownWindow" ? nil : .init(id: focused, pid: target.processIdentifier, launchDate: launch)
  }, pressButton: { button, target, expected, _ in
    #expect(target == app && expected == 11)
    guard focused == expected, scenario != "missing" else { return false }

    pressed.append(button.id)
    if scenario == "changedWindow" { focused = 12 }
    return true
  }, openEditor: { Issue.record("Unexpected editor launch") })
  runner.loadConfiguration(approved)
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run("chain", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
  }
  #expect(captures == 0)
  if scenario == "success" {
    #expect(try await runner.run("chain") == .succeeded)
    #expect(pressed == ["b1", "b2", "b3"])
  } else {
    await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run("chain") }
    #expect(pressed == (scenario == "changedWindow" ? ["b1"] : []))
  }
  #expect(captures == 1)
}

@MainActor
@Test(arguments: [
  (true, false, true, MenuBarRoute.named),
  (true, false, false, .named),
  (true, true, true, .original),
  (true, true, false, nil),
  (false, false, true, .original),
  (false, false, false, nil),
])
private func `manual menu bar dispatch preserves the original app for current app and pinned input workflows`(
  named: Bool, pinned: Bool, hasOriginal: Bool, expectedRoute: MenuBarRoute?,
) async throws {
  let command = Command.MenuBar(
    application: named ? .init(
      bundleIdentifier: "com.example.fixture", bundleName: "Fixture", path: "/Applications/Fixture.app",
    ) : nil,
    tokens: [.menuItem(name: "File")],
  )
  let original: NSRunningApplication? = hasOriginal ? .current : nil
  var routes: [MenuBarRoute] = []
  let changed = try await ServiceRunner.executeMenuBar(
    command, origin: .manual, hasPinnedInputTarget: pinned, originalFrontmostApplication: original,
    runNamed: { routes.append(.named); return true },
    runInOriginal: { application in
      #expect(application == original)
      routes.append(.original)
      return false
    },
  )
  #expect(routes == (expectedRoute.map { [$0] } ?? []))
  #expect(changed == (expectedRoute == .named))
}

@MainActor
@Test(arguments: [
  ("saved-mouse", nil as Command.UIElement.Role?), ("saved-menu", nil), ("saved-last-app", nil), (
    "saved-ui-element",
    nil
  ),
  ("saved-ui-element", .staticText), ("saved-ui-element", .wildcard),
])
func `saved manual actions reject unapproved and nonmanual runs`(
  id: String,
  uiElementRole: Command.UIElement.Role?
) async throws {
  let pending = try await importManualActions(uiElementRole: uiElementRole)
  if let uiElementRole {
    let row = try #require(pending.configurations.flatMap(\.groups).flatMap(\.workflows).first { $0.id == id }?.commands
      .first)
    guard case let .uiElement(command) = row.content else {
      Issue.record("Expected a UI Element fixture for \(uiElementRole)")
      return
    }

    #expect(command.role == uiElementRole)
    #expect(command.property == (uiElementRole == .staticText ? .value : .title))
  }
  let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
  runner.loadConfiguration(pending)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
    try await runner.run(id)
  }
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  runner.loadConfiguration(approved)
  let origins: [WorkflowRuntime.Origin] = [
    .keyboardTrigger(processIdentifier: 1),
    .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
  ]
  for origin in origins {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run(id, origin: origin)
    }
  }
}

@MainActor
@Test func `saved last application has no effect without history`() async throws {
  let pending = try await importManualActions()
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
  runner.loadConfiguration(approved)
  // Leave the history monitor stopped so there cannot be a predecessor to activate.
  #expect(try await runner.run("saved-last-app") == .noOp)
}
