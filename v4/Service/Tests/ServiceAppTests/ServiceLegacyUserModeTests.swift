import AppKit
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

private let legacyUserModesFixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .appending(path: "../../../Scripts/Fixtures/LegacyUserModes.json")
  .standardizedFileURL

@Test func `User Mode workflow values use v3 status formatting`() {
  #expect(ServiceWorkflowValues.legacyUserModeOutput(.enable, name: "Mode", isEnabled: true) == "Mode ✅")
  #expect(ServiceWorkflowValues.legacyUserModeOutput(.disable, name: "Mode", isEnabled: false) == "Mode ⏸️")
  #expect(ServiceWorkflowValues.legacyUserModeOutput(.toggle, name: "Mode", isEnabled: true) == "Mode: ✅")
  #expect(ServiceWorkflowValues.legacyUserModeOutput(.toggle, name: "Mode", isEnabled: false) == "Mode: ⏸️")
}

@MainActor
@Test func `approved manual User Mode commands preserve only surviving session modes`() async throws {
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: legacyUserModesFixture).document
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
  defer { runner.stop() }
  let first = LegacyUserModeState.Key(configurationID: "first", modeID: "shared")
  let second = LegacyUserModeState.Key(configurationID: "second", modeID: "shared")
  let other = LegacyUserModeState.Key(configurationID: "first", modeID: "other")

  runner.loadConfiguration(pending)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("enable") }
  runner.loadConfiguration(approved)
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run("enable", origin: .keyboardTrigger(processIdentifier: 1))
  }
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run(
      "enable",
      origin: .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated")
    )
  }
  #expect(try await runner.run("disable") == .noOp)
  #expect(try await runner.run("enable") == .succeeded)
  #expect(try await runner.run("enable") == .noOp)
  #expect(runner.legacyUserModes.enabledModes == [first])
  #expect(try await runner.run("toggle") == .succeeded)
  #expect(try await runner.run("enable-second") == .succeeded)
  #expect(runner.legacyUserModes.enabledModes == [first, second, other])

  var file = try #require(approved.file)
  file.configurations[1].userModes = nil
  try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
  #expect(runner.legacyUserModes.enabledModes == [first, other])
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("enable-second") }
  #expect(try await runner.run("disable") == .succeeded)
  #expect(try await runner.run("toggle") == .succeeded)
  #expect(runner.legacyUserModes.enabledModes.isEmpty)

  runner.loadConfiguration(approved)
  #expect(try await runner.run("enable-second") == .succeeded)
  runner.configurationReloadFailed = true
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
  await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await runner.run("enable-second") }
  runner.configurationReloadFailed = false // Same-snapshot recovery.
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
  #expect(try await runner.run("enable-second") == .succeeded)
  runner.loadConfiguration(pending)
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("enable-second") }
  runner.loadConfiguration(approved)
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
}

@MainActor
@Test(arguments: [false, true])
func `a reviewed isolated keyboard pair owns input only in its session mode`(reactivate: Bool) async throws {
  let app = try injectedKeyboardTarget()
  let mode = #"{"id":"m","name":"Mode","isEnabled":true}"#
  let source = """
  [{"id":"c","name":"Config","userModes":[\(mode)],"groups":[
    {"id":"controls","name":"Controls","workflows":[{"id":"enable","name":"Enable","commands":[
      {"builtInCommand":{"kind":{"userMode":{"action":"enable","mode":\(mode)}},"meta":{"id":"on","name":"Enable",\
  "enabled":true}}}]}]},
    {"id":"conditional","name":"Conditional","userModes":[\(mode)],"workflows":[
      {"id":"pair","name":"Keys","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,\
  "shortcuts":[{"key":"g","modifiers":["fn"]}]}},
       "commands":[
         {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a",\
  "modifiers":["@"]}]}}},"meta":{"id":"a","name":"First","enabled":true}}},
         {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"b",\
  "modifiers":["@"]}]}}},"meta":{"id":"b","name":"Second","enabled":true}}}
       ]}]}]}]
  """
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  var file = try #require(draft.file)
  #expect(!file.hasImportedKeyboardRoutes)
  try file.importOriginalKeyboardTriggers(in: "conditional", layout: layout)
  let reviewed = try await ConfigurationWriter
    .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
  file = try #require(reviewed.file)
  let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["pair"])
  #expect(route.requiredModeID == "m" && route.dispatchesRepeat == nil)
  let key = try #require(route.keys.first)
  var posted: [String] = []
  let runner = ServiceRunner(
    frontmostApplication: { app },
    hasAccessibility: { true },
    canPost: { true },
    postKeyboardSequence: { command, _, target in
      #expect(target == app)
      posted.append(command.meta.id)
      return true
    },
    openEditor: { Issue.record("Unexpected editor") }
  )
  let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(app)
  defer { keyboard.stop(); keyboard.stopRemapping(); runner.stop() }
  runner.loadConfiguration(reviewed)
  let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
  #expect(try await runner.run("pair", origin: origin, matchedApplication: app) == .noOp)
  var modes = runner.legacyUserModes
  var checks = 0
  var dispatches = 0
  let modeKey = LegacyUserModeState.Key(configurationID: "c", modeID: "m")
  keyboard.replace(
    from: reviewed,
    activeModeID: nil,
    pressPeek: { _, _ in nil },
    releasePeek: { _, _ in },
    run: { _, _ in Issue.record("Missing target") },
    runMatchedMenu: { id, target in
      dispatches += 1
      do { _ = try await runner.run(id, origin: origin, matchedApplication: target) }
      catch { Issue.record(error) }
    },
    modeActivation: { checks += 1; return modes.generation($0, enabled: $1) }
  )
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
  event.flags = .init(rawValue: key.flags)
  event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
  for enabled in [false, true] {
    if enabled { #expect(try await runner.run("enable") == .succeeded) }
    modes = runner.legacyUserModes
    for (type, repeating) in [(CGEventType.keyDown, 0), (.keyDown, 1), (.keyUp, 0)] {
      event.type = type
      event.setIntegerValueField(.keyboardEventAutorepeat, value: Int64(repeating))
      #expect((tap.deliver(type: type, event: event) == nil) == enabled)
    }
  }
  let deadline = ContinuousClock.now + .seconds(1)
  if reactivate {
    let before = checks
    _ = try modes.apply(.disable, to: modeKey)
    _ = try modes.apply(.enable, to: modeKey)
    while checks == before, ContinuousClock.now < deadline { await Task.yield() }
    #expect(checks > before && dispatches == 0 && posted.isEmpty)
    return
  }
  while posted.count < 2, ContinuousClock.now < deadline { await Task.yield() }
  #expect(posted == ["a", "b"])
  // A mode cannot take over an existing unconditional root with a stale review.
  var collision = file
  collision.configurations[0].groups[0].workflows[0].trigger = file.configurations[0].groups[1].workflows[0].trigger
  #expect(collision.approvedImportedKeyboardRoutes(layout: layout)["pair"] == nil)
  file.configurations[0].userModes = nil
  #expect(file.approvedImportedKeyboardRoutes(layout: layout)["pair"] == nil)
}

@MainActor
@Test(arguments: [
  "space.desktop",
  "window.move.to-desktop",
  "extra",
  "later",
  "unknown",
  "disabled",
  "repeat",
  "launch",
  "secure",
  "queued",
  "timeout"
])
func `reviewed Desktop fallback never executes a shell or overrides an active mode`(operation: String) async throws {
  let paired = ["launch", "secure", "queued", "timeout"].contains(operation)
  let commands = #"""
  {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"2","modifiers":["@",\#
  "^"]}]}}},"meta":{"id":"a","name":"","enabled":true}}},
  {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"2","modifiers":["@",\#
  "^"]}]}}},"meta":{"id":"b","name":"","enabled":true}}},
  {"applicationCommand":{"action":"peek","application":{"bundleIdentifier":"example.test","bundleName":"Test",\#
  "displayName":"Test","path":"/Applications/Test.app"},"meta":{"id":"p","name":"","enabled":true},\#
  "modifiers":["background","onlyIfNotRunning"]}}
  """#
  let mode = #"{"id":"m","name":"Example","isEnabled":false}"#
  let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"2","modifiers":["fn"]}]}}"#
  let verb = operation == "window.move.to-desktop" ? operation : "space.desktop"
  let source = #"""
  [{"id":"c","name":"Example","userModes":[\#(operation == "unknown" ? "" : mode)],"groups":[
    {"id":"mode","name":"Conditional","userModes":[\#(mode)],"workflows":[
      {"id":"conditional","name":"Conditional","execution":"serial","trigger":\#(trigger),\#
  "commands":[\#(paired ? commands : "")]}]},
    {"id":"bridge","name":"Imported","workflows":[
      {"id":"desktop","name":"Desktop","execution":"serial","trigger":\#(trigger),"commands":[
        {"scriptCommand":{"kind":{"shellScript":{}},"meta":{"id":"s","name":"Desktop","enabled":true},
          "source":{"inline":{"_0":"#!/bin/zsh\nexec \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" \#
  command run \#(verb) 2\#(operation == "extra" ? "; false" : "")"}}}}]}]},
    {"id":"control","name":"Control","workflows":[{"id":"enable","name":"Enable","commands":[
      {"builtInCommand":{"kind":{"userMode":{"action":"enable","mode":\#(mode)}},"meta":{"id":"on","name":"Enable",\#
  "enabled":true}}}]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
  var file = try #require(imported.document.file)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let archive = file.configurations[0].groups[1].workflows[0].commands[0].legacyPayload
  #expect(file.configurations[0].groups[1].workflows[0].importedKeyboardRoute == nil)
  if operation == "later" { file.configurations[0].groups[2].workflows[0].trigger = .init(trigger) }
  if operation == "disabled" { file.configurations[0].groups[1].workflows[0].isEnabled = false }
  if operation == "repeat" {
    file.configurations[0].groups[1].workflows[0].trigger = .init(trigger.replacingOccurrences(
      of: "false",
      with: "true"
    ))
  }
  if paired {
    #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
    try file.importOriginalKeyboardTriggers(in: "mode", layout: layout)
    var alone = file
    alone.requiresActivationReview = false
    #expect(alone.approvedImportedKeyboardRoutes(layout: layout)["conditional"] == nil)
  }
  try file.importOriginalKeyboardTriggers(in: "bridge", layout: layout)
  #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(file.encoded()))
    .document
  file = try #require(approved.file)
  let routes = file.approvedImportedKeyboardRoutes(layout: layout)
  if operation != verb, !paired {
    #expect(routes["desktop"] == nil)
    return
  }
  let route = try #require(routes["desktop"])
  #expect(route.desktopFallback?.inactiveModeID == "m")
  #expect(file.configurations[0].preferredImportedKeyboardGroupIDs == nil)
  #expect(file.configurations[0].groups[1].workflows[0].commands[0].legacyPayload?.source == archive?.source)
  #expect(file.activationReview().keyboardOnlyWorkflows
    .map(\.id) == (paired ? ["conditional", "desktop"] : ["desktop"]))
  if paired {
    #expect(routes["conditional"]?.modeLaunch?.ownerID == "desktop")
    var changed = file
    changed.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = .init("{}")
    let remaining = changed.approvedImportedKeyboardRoutes(layout: layout)
    #expect(remaining["conditional"] == nil && remaining["desktop"] == route)
  }
  var stale = file
  stale.configurations[0].groups[1].workflows[0].commands[0].legacyPayload = try .init(#require(archive?.source) + " ")
  #expect(stale.approvedImportedKeyboardRoutes(layout: layout)["desktop"] == nil)
  stale = file
  stale.configurations[0].groups[0].workflows[0].isEnabled = false
  #expect(stale.approvedImportedKeyboardRoutes(layout: layout)["desktop"] == nil)
  let app = try injectedKeyboardTarget()
  var actions: [String] = []
  var secure = false
  var processes: [GuardedApplicationLaunch.Process] = []
  let path = URL(fileURLWithPath: "/Applications/Test.app", isDirectory: true)
  let executable = path.appendingPathComponent("Contents/MacOS/Test")
  let host = ModeLaunchHost(registrations: { id in
    [.init(url: path, info: ["CFBundleIdentifier": id], executable: executable)]
  }, running: { _ in processes }, tap: { key, target, _ in
    #expect(key == routes["conditional"]?.modeLaunch?.output && target == app)
    actions.append("tap")
    if operation == "secure" { secure = true }
  }, open: { url, activates, _ in
    #expect(url == path && !activates)
    actions.append("open")
    if operation == "timeout" { return nil }
    let process = GuardedApplicationLaunch.Process(
      pid: 123,
      launched: Date(),
      identifier: "example.test",
      wrapper: path,
      executable: executable
    )
    processes.append(process)
    return process
  })
  let runner = ServiceRunner(
    frontmostApplication: { app },
    hasAccessibility: { true },
    canPost: { true },
    secureInput: { secure },
    modeHost: host,
    recordAction: {
      switch $0 {
      case .space(.desktop(2)): actions.append("space.desktop")
      case .moveWindowToDesktop(2): actions.append("window.move.to-desktop")
      default: Issue.record("Unexpected action")
      }
    },
    openEditor: { Issue.record("Unexpected editor") }
  )
  let activeRunner = ServiceRunner(
    frontmostApplication: { app },
    hasAccessibility: { true },
    canPost: { true },
    secureInput: { secure },
    modeHost: host,
    openEditor: { Issue.record("Unexpected editor") }
  )
  defer { runner.stop(); activeRunner.stop() }
  runner.loadConfiguration(approved)
  activeRunner.loadConfiguration(approved)
  let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
  if paired {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("conditional") }
    #expect(try await runner.run("conditional", origin: origin, matchedApplication: app) == .noOp)
  }
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("desktop", origin: origin) }
  let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(app)
  defer { keyboard.stop(); keyboard.stopRemapping() }
  var modes = runner.legacyUserModes
  let key = LegacyUserModeState.Key(configurationID: "c", modeID: "m")
  var completed = false
  keyboard.replace(
    from: approved,
    activeModeID: nil,
    pressPeek: { _, _ in nil },
    releasePeek: { _, _ in },
    run: { _, _ in Issue.record("Unexpected unconditional dispatch") },
    runMatchedMenu: { id, target in
      let expected: ServiceIPC.RunOutcome = id == "desktop" || operation == "launch" ? .succeeded : .noOp
      let executor = id == "conditional" ? activeRunner : runner
      do { #expect(try await executor.run(id, origin: origin, matchedApplication: target) == expected) }
      catch { Issue.record(error) }
      completed = true
    },
    modeActivation: { modes.generation($0, enabled: $1) }
  )
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: route.keys[0].code, keyDown: true))
  event.flags = .init(rawValue: route.keys[0].flags)
  event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
  for active in paired ? [false, true] : [true, false] {
    if paired, active {
      #expect(try await activeRunner.run("enable") == .succeeded)
    }
    _ = try modes.apply(active ? .enable : .disable, to: key)
    for (type, repeating) in [(CGEventType.keyDown, 0), (.keyDown, 1), (.keyUp, 0)] {
      event.type = type
      event.setIntegerValueField(.keyboardEventAutorepeat, value: Int64(repeating))
      #expect((tap.deliver(type: type, event: event) != nil) == (active && !paired))
    }
    if paired {
      if active, operation == "queued" {
        _ = try modes.apply(.disable, to: key)
        _ = try modes.apply(.enable, to: key)
        await Task.yield()
      } else {
        let end = ContinuousClock.now + .seconds(1)
        while !completed, ContinuousClock.now < end { await Task.yield() }
        #expect(completed)
        completed = false
      }
    }
  }
  if paired {
    let tail = operation == "queued" ? [] : operation == "secure" ? ["tap"] : ["tap", "tap", "open"]
    #expect(actions == [verb] + tail)
    return
  }
  let deadline = ContinuousClock.now + .seconds(1)
  while !completed, ContinuousClock.now < deadline { await Task.yield() }
  #expect(completed && actions == [verb])
}

@MainActor
@Test(arguments: ["direct", "manualScript", "failedScript", "pauseResume", "menu"])
func `mode-gated passthrough Escape is not promoted to an unconditional disable`(_ scenario: String) async throws {
  let app = try injectedKeyboardTarget()
  let bundle = try #require(app.bundleIdentifier)
  let mode = #"{"id":"m","name":"Mode","isEnabled":false}"#
  let entry = scenario == "direct" ? "" : #"""
  {"scriptCommand":{"kind":{"appleScript":{"variant":{"regular":{}}}},"source":{"inline":{"_0":"never execute"}},\#
  "meta":{"id":"inactive","name":"Disabled","enabled":false}}},
  {"scriptCommand":{"kind":{"appleScript":{"variant":{"regular":{}}}},"source":{"inline":{"_0":"inert fixture"}},\#
  "meta":{"id":"manual","name":"Manual","enabled":true}}},
  """#
  let source = """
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
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: imported.document).document
  var file = try #require(approved.file)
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
    var dependent = exit
    dependent.requiredModeID = "m"
    #expect(ConfigurationFile.sessionModeExits(in: ["exit": exit, "dependent": dependent]).isEmpty)
  }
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
      do { #expect(try await runner.run(id, origin: origin, matchedApplication: target) == .succeeded) }
      catch { Issue.record(error) }
      calls += 1
    },
    modeActivation: { runner.legacyUserModes.generation($0, enabled: $1) }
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
  #expect(dispatches == (scenario == "manualScript" ? 1 : 0))
  #expect(runner.sessionModeMenu.items.first?.enabled == false)
  file.configurations[0].groups[1].userModes = nil
  #expect(file.approvedImportedKeyboardRoutes(layout: layout)["disable"] == nil)
}

@MainActor
@Test func `nested User Mode commands use the child owner and reject a reload during execution`() async throws {
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: legacyUserModesFixture).document
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  var file = try #require(approved.file)
  let dock = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(#"""
  {"id":"probe","name":"Probe","content":{"dock":{"_0":"showDesktop","metadata":{"id":"probe","name":"Probe",\#
  "enabled":true}}}}
  """#.utf8))
  let call = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(#"""
  {"id":"call","name":"Call","content":{"runWorkflow":{"_0":{"workflowID":"enable-second","meta":{"id":"call",\#
  "name":"Call","enabled":true}}}}}
  """#.utf8))
  file.configurations[0].groups[0].workflows[0].commands = [dock, call]
  let document = try ConfigurationReader.parse(JSONEncoder().encode(file))
  file.configurations[0].groups[0].workflows[0].name = "New Revision"
  let reloaded = try ConfigurationReader.parse(JSONEncoder().encode(file))

  var duringProbe: (() -> Void)?
  let runner = ServiceRunner(runSavedSystemAction: { _ in
    duringProbe?()
    return .invoked
  }, openEditor: { Issue.record("Unexpected editor launch") })
  defer { runner.stop() }
  runner.loadConfiguration(document)
  #expect(try await runner.run("enable") == .succeeded)
  #expect(runner.legacyUserModes.enabledModes == [.init(configurationID: "second", modeID: "shared")])
  runner.loadConfiguration(pending)
  runner.loadConfiguration(document)

  duringProbe = { [weak runner] in runner?.loadConfiguration(reloaded) }
  await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await runner.run("enable") }
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
}
