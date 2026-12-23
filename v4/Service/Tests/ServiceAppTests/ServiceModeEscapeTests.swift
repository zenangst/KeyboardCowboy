import AppKit
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
@Test(arguments: ["direct", "manualScript", "failedScript", "pauseResume", "menu"])
func `mode-gated passthrough Escape is not promoted to an unconditional disable`(_ scenario: String) async throws {
  let app = try injectedKeyboardTarget()
  let bundle = try #require(app.bundleIdentifier)
  let source = modeEscapeSource(bundle: bundle, scenario: scenario)
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: imported.document).document
  let file = try #require(approved.file)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  #expect(KeyboardActivation.importedSession(file: file, layout: layout) == nil)
  var pause: (() -> Void)?
  var dispatches = 0
  let runner = ServiceRunner(frontmostApplication: { app }, makeScriptDispatcher: {
    dispatches += 1
    pause?()
    return makeDispatcher { source, id in
      #expect(source == "inert fixture" && id == "manual")
      if scenario == "failedScript" { throw ServiceIPC.Failure.workflowFailed }
      return nil
    }
  }, openEditor: { Issue.record("Unexpected editor launch") })
  defer { runner.stop() }
  runner.loadConfiguration(imported.document)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("enable") }
  runner.loadConfiguration(approved)
  #expect(runner.sessionModeMenu.items.isEmpty)
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run("enable", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
  }
  #expect(dispatches == 0 && runner.legacyUserModes.enabledModes.isEmpty)
  if scenario == "pauseResume" || scenario == "failedScript" {
    if scenario == "pauseResume" {
      pause = { [weak runner] in
        runner?.setWorkflowsEnabled(false)
        runner?.setWorkflowsEnabled(true)
      }
    }
    let failure = scenario == "pauseResume" ? ServiceIPC.Failure.workflowsPaused : .workflowFailed
    await #expect(throws: failure) { try await runner.run("enable") }
    #expect(dispatches == 1 && runner.legacyUserModes.enabledModes.isEmpty)
    return
  }
  try await verifyEscapeMode(app: app, runner: runner, approved: approved, scenario: scenario, layout: layout)
  #expect(dispatches == (scenario == "manualScript" ? 1 : 0))
  #expect(runner.sessionModeMenu.items.first?.enabled == false)
}

@MainActor private func verifyEscapeMode(
  app: NSRunningApplication, runner: ServiceRunner, approved: ConfigurationDocument, scenario: String,
  layout: KeyCodeSystem.Layout.ShortcutLookup,
) async throws {
  let bundle = try #require(app.bundleIdentifier)
  var file = try #require(approved.file)
  if scenario != "menu" {
    #expect(try await runner.run("enable") == .succeeded)
    #expect(runner.legacyUserModes.enabledModes == [.init(configurationID: "c", modeID: "m")])
  }
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run("disable", origin: .keyboardTrigger(processIdentifier: 1))
  }
  try file.importOriginalKeyboardTriggers(in: "conditional", layout: layout)
  #expect(file.requiresActivationReview)
  let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
  let reviewed = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  file = try #require(reviewed.file)
  let exit = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["disable"])
  #expect(exit.disableModeID == "m")
  try verifyNativeModeExit(file, layout: layout, exit: exit)
  var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
  let key = try #require(exit.keys.first)
  #expect(session.keyDown(key.signature, isRepeat: false, bundle: "org.example.Other").match == .noMatch)
  let decision = session.keyDown(key.signature, isRepeat: false, bundle: bundle)
  #expect(decision.match == .exact("disable") && decision.disposition == .passThrough)
  if scenario == "menu" {
    runner.loadConfiguration(pending)
    #expect(runner.sessionModeMenu.items.isEmpty)
  }
  runner.loadConfiguration(reviewed)
  if scenario == "menu" {
    try verifyEscapeMenu(runner, bundle: bundle, approved: approved, reviewed: reviewed)
    var dependent = exit
    dependent.requiredModeID = "m"
    #expect(ConfigurationFile.sessionModeExits(in: ["exit": exit, "dependent": dependent]).isEmpty)
  }
  try await deliverEscape(app: app, runner: runner, reviewed: reviewed, key: key)
  file.configurations[0].groups[1].userModes = nil
  #expect(file.approvedImportedKeyboardRoutes(layout: layout)["disable"] == nil)
}

@MainActor private func verifyEscapeMenu(
  _ runner: ServiceRunner, bundle: String, approved: ConfigurationDocument, reviewed: ConfigurationDocument,
) throws {
  let item = try #require(runner.sessionModeMenu.items.first)
  #expect(!item.enabled && item.name.contains(bundle))
  #expect(runner.toggleSessionMode(item))
  #expect(!runner.toggleSessionMode(item))
  let enabled = try #require(runner.sessionModeMenu.items.first)
  #expect(enabled.enabled && runner.toggleSessionMode(enabled))
  #expect(!runner.toggleSessionMode(item))
  let beforePause = try #require(runner.sessionModeMenu.items.first)
  #expect(runner.toggleSessionMode(beforePause))
  runner.setWorkflowsEnabled(false)
  #expect(runner.sessionModeMenu.items.isEmpty && runner.legacyUserModes.enabledModes.isEmpty)
  runner.setWorkflowsEnabled(true)
  #expect(!runner.toggleSessionMode(beforePause))
  let beforeReload = try #require(runner.sessionModeMenu.items.first)
  #expect(runner.toggleSessionMode(beforeReload))
  runner.loadConfiguration(approved)
  #expect(runner.legacyUserModes.enabledModes.isEmpty && runner.sessionModeMenu.items.isEmpty)
  runner.loadConfiguration(reviewed)
  #expect(!runner.toggleSessionMode(beforeReload))
  let beforeFailure = try #require(runner.sessionModeMenu.items.first)
  runner.configurationReloadFailed = true
  #expect(runner.sessionModeMenu.items.isEmpty)
  runner.configurationReloadFailed = false
  #expect(!runner.toggleSessionMode(beforeFailure))
  let current = try #require(runner.sessionModeMenu.items.first)
  #expect(runner.toggleSessionMode(current))
  #expect(runner.legacyUserModes.enabledModes == [.init(configurationID: "c", modeID: "m")])
}

private func verifyNativeModeExit(
  _ file: ConfigurationFile, layout: KeyCodeSystem.Layout.ShortcutLookup, exit: ConfigurationFile.ImportedKeyboardRoute,
) throws {
  var native = file
  try native.configurations[0].groups[1].reserveShortcuts(withholding: [])
  native.schemaVersion = ConfigurationFile.nativeVersion
  #expect(native.approvedImportedKeyboardRoutes(layout: layout)["disable"] == exit)
  let group = native.configurations[0].groups[1]
  var row = group.workflows[0]
  #expect(native.originalModeExit(group, row, configurationID: "c") == "m")
  row.keyboardBinding?.shortcuts[0].modifiers = []
  #expect(native.originalModeExit(group, row, configurationID: "c") == nil)
  row = group.workflows[0]
  row.keyboardBinding?.allowRepeat = false
  #expect(native.originalModeExit(group, row, configurationID: "c") == nil)
}

@MainActor private func deliverEscape(
  app: NSRunningApplication, runner: ServiceRunner, reviewed: ConfigurationDocument,
  key: ConfigurationFile.ImportedKeyboardRoute.Key,
) async throws {
  let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
  let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(app)
  defer { keyboard.stop(); keyboard.stopRemapping() }
  var calls = 0
  keyboard.replace(
    from: reviewed,
    activeModeID: nil,
    pressPeek: { _, _ in nil },
    releasePeek: { _, _ in },
    run: { _, _ in Issue.record("Unpinned exit") },
    runMatchedMenu: { id, target in
      do { #expect(try await runner.run(id, origin: origin, matchedApplication: target) == .succeeded) } catch {
        Issue.record(error)
      }
      calls += 1
    },
    modeActivation: { runner.legacyUserModes.generation($0, enabled: $1) },
  )
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
  event.flags = .init(rawValue: key.flags)
  event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
  for (type, repeating) in [(CGEventType.keyDown, 0), (.keyDown, 1), (.keyUp, 0)] {
    event.type = type
    event.setIntegerValueField(.keyboardEventAutorepeat, value: Int64(repeating))
    #expect(tap.deliver(type: type, event: event) != nil)
  }
  let deadline = ContinuousClock.now + .seconds(1)
  while calls == 0, ContinuousClock.now < deadline { await Task.yield() }
  #expect(calls == 1)
  event.type = .keyDown
  #expect(tap.deliver(type: .keyDown, event: event) != nil)
  await Task.yield()
  #expect(calls == 1)
  #expect(try await runner.run("disable", origin: origin, matchedApplication: app) == .noOp)
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
}

@MainActor private func modeEscapeSource(
  bundle: String,
  scenario: String,
) -> String {
  let mode = #"{"id":"m","name":"Mode","isEnabled":false}"#
  let entry = scenario == "direct" ? "" : #"""
  {"scriptCommand":{"kind":{"appleScript":{"variant":{"regular":{}}}},"source":{"inline":{"_0":"never execute"}},\#
  "meta":{"id":"inactive","name":"Disabled","enabled":false}}},
  {"scriptCommand":{"kind":{"appleScript":{"variant":{"regular":{}}}},"source":{"inline":{"_0":"inert fixture"}},\#
  "meta":{"id":"manual","name":"Manual","enabled":true}}},
  """#
  return """
  [{"id":"c","name":"Config","userModes":[\(mode)],"groups":[
    {"id":"global","name":"Global","workflows":[{"id":"enable","name":"Enable","execution":"concurrent",\
  "commands":[\(entry)
      {"builtInCommand":{"kind":{"userMode":{"action":"enable","mode":\(mode)}},"meta":{"id":"on","name":"Enable",\
  "enabled":true}}}]}]},
    {"id":"conditional","name":"Conditional","userModes":[\(mode)],"rule":{"allowedBundleIdentifiers":["\(bundle)"]},
     "workflows":[{"id":"disable","name":"Disable","trigger":{"keyboardShortcuts":{"passthrough":true,\
  "shortcuts":[{"key":"⎋"}]}},
       "commands":[{"builtInCommand":{"kind":{"userMode":{"action":"disable","mode":\(mode)}},"meta":{"id":"off",\
  "name":"Disable","enabled":true}}}]}]}]}]
  """
}
