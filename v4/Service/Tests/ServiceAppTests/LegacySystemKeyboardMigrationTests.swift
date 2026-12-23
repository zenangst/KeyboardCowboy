import AppKit
import Configuration
import KeyCodeSystem
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct LegacySystemKeyboardMigrationTests {
  @Test(arguments: [
    "applicationWindows",
    "missionControl",
    "showDesktop",
    "showNotificationCenter",
    "fillAllOpenWindows",
    "minimizeAllOpenWindows",
  ])
  func `reviewed system shortcut`(_ action: String) async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let json = """
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["\(bundle)"]},\
    "workflows":[
      {"id":"w","name":"Action","commands":[{"systemCommand":{"kind":"\(action)","meta":{"id":"s","name":"Action",\
    "enabled":true}}}],
       "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"d","modifiers":["@"]}]}}}
    ]}]}]
    """
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(json.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let pending = try #require(draft.document.file)
    #expect(draft.requiresSeparateActivationReview && pending.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    var dispatched: [String] = []
    let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, makeScriptDispatcher: {
      makeDispatcher { _, _ in Issue.record("Unexpected script"); return nil }
    }, runSavedSystemAction: { action, _ in
      dispatched.append(action.rawValue)
      return .invoked
    }, secureInput: { false }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(draft.document)
    await #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
      try await runner.run("w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let active = try #require(approved.file)
    #expect(try active.workflowForRun("w").commands.allSatisfy { $0.legacyPayload == nil })
    let route = try #require(active.approvedImportedKeyboardRoutes(layout: layout)["w"])
    checkBindingWithoutHost(active, layout: layout, action: action)
    #expect(route.systemAction == action && route.allowedBundles == [bundle])
    #expect(route.dispatchesRepeat != true)
    #expect(try !active.workflowForRun("w").hasOnlyRepeatableCommands)
    try checkPressAndRelease(active, layout: layout, route: route, bundle: bundle)
    runner.loadConfiguration(approved)
    #expect(try await runner.run("w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
    #expect(runner.originalRoutes?.routes["w"] == route)
    #expect(try await runner.run("w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
    #expect(dispatched == [action, action])
    runner.loadConfiguration(draft.document)
    #expect(runner.originalRoutes == nil)
  }

  private func checkPressAndRelease(
    _ active: ConfigurationFile, layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    route: ConfigurationFile.ImportedKeyboardRoute, bundle: String,
  ) throws {
    var session = try #require(KeyboardActivation.importedSession(file: active, layout: layout))
    let signature = try #require(route.keys.first?.signature)
    #expect(session.keyDown(signature, isRepeat: false, bundle: "org.example.Other").match == .noMatch)
    for _ in 0 ..< 2 {
      #expect(session.keyDown(signature, isRepeat: false, bundle: bundle).match == .exact("w"))
      #expect(session.keyDown(signature, isRepeat: true, bundle: bundle).disposition == .suppress)
      session.keyUp()
    }
  }

  private func checkBindingWithoutHost(
    _ active: ConfigurationFile, layout: KeyCodeSystem.Layout.LegacyShortcutLookup, action: String,
  ) {
    let keyboard = KeyboardActivation()
    var installed: ServiceRunner.OriginalRoutes?
    keyboard.cacheOriginalRoutes = { installed = $0 }
    var needsPosting = false
    _ = keyboard.installImported(
      active, layout: layout,
      callbacks: .init(modeActivation: { _, _ in nil }, runInactive: nil, switchLastApp: nil, allowAppleScript: false),
      canReplay: true, needsPosting: &needsPosting,
    )
    #expect(installed?.routes["w"]?.systemAction == action)
    #expect((keyboard.importedSession == nil) == (action == "showNotificationCenter"))
  }

  @Test func `scoped system terminal wins over global`() async throws {
    func group(_ id: String, rule: String, action: String, key: String = "d") -> String {
      """
      {"id":"\(id)","name":"Group",\(rule)"workflows":[{"id":"\(id)","name":"Action",
      "commands":[{"systemCommand":{"kind":"\(action)","meta":{"id":"s","name":"Action","enabled":true}}}],
      "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"\(key)","modifiers":["@"]}]}}}]}
      """
    }
    let scoped = #""rule":{"allowedBundleIdentifiers":["org.example.Scoped"]},"#
    let groups = [
      group("global", rule: "", action: "missionControl"),
      group("scoped", rule: scoped, action: "showDesktop"),
      group("peek", rule: "", action: "activateLastApplication", key: "a"),
    ]
    let json = #"[{"id":"c","name":"Config","groups":[\#(groups.joined(separator: ","))]}]"#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(json.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let active = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    #expect(active.configurations
      .flatMap(\.groups)
      .flatMap(\.workflows)
      .flatMap(\.commands)
      .allSatisfy { $0.kind == "systemCommand" && $0.legacyPayload == nil })
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = active.approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["global", "scoped"])
    let signature = try #require(routes["global"]?.keys.first?.signature)
    var session = try #require(KeyboardActivation.importedSession(file: active, layout: layout))
    #expect(session.keyDown(signature, isRepeat: false, bundle: "org.example.Scoped").match == .exact("scoped"))
    session.keyUp()
    #expect(session.keyDown(signature, isRepeat: false, bundle: "org.example.Other").match == .exact("global"))
  }
}
