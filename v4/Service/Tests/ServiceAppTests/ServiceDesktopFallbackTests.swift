import AppKit
@testable import Configuration
import CryptoKit
import Foundation
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
@Test func `withholding a workspace retains the conditional claim guarding a Desktop fallback`() async throws {
  let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"2","modifiers":["fn"]}]}}"#
  let source = desktopSource(operation: "space.desktop", paired: false, trigger: trigger, verb: "space.desktop")
    .replacingOccurrences(of: #""commands":[]"#, with: #"""
    "commands":[{"bundledCommand":{"kind":{"workspace":{"command":{"appToggleModifiers":["@"]}}},
      "meta":{"id":"retired","name":"Retired","enabled":true}}}]
    """#)
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
  var file = try #require(imported.document.file)
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  try file.importOriginalKeyboardTriggers(in: "bridge", layout: layout)
  file.requiresActivationReview = false
  let owners = file.approvedImportedKeyboardRoutes(layout: layout)
  #expect(owners["desktop"]?.desktopFallback?.inactiveModeID == "m")
  let bytes = try file.withholdingIncompleteWorkflows(layout: layout).encoded()
  var projected = try #require(ConfigurationReader.parse(bytes).file)
  #expect(projected.configurations[0].groups[0].workflows.isEmpty)
  #expect(projected.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  projected.requiresActivationReview = false
  #expect(projected.approvedImportedKeyboardRoutes(layout: layout) == owners)
  #expect(projected.legacyKeyboardRoutes(layout: layout, requireMarker: false)["conditional"] == nil)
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
  "timeout",
])
func `reviewed Desktop fallback never executes a shell or overrides an active mode`(operation: String) async throws {
  let paired = ["launch", "secure", "queued", "timeout"].contains(operation)
  let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"2","modifiers":["fn"]}]}}"#
  let verb = operation == "window.move.to-desktop" ? operation : "space.desktop"
  let source = desktopSource(operation: operation, paired: paired, trigger: trigger, verb: verb)
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  guard let (approved, routes) = try await approveDesktop(
    url: url, operation: operation, paired: paired, trigger: trigger, verb: verb,
  ) else { return }

  let app = try injectedKeyboardTarget()
  let fixture = DesktopFallback(operation: operation, paired: paired, app: app)
  try await fixture.verify(approved, routes: routes, verb: verb)
}

@MainActor
@Test func `mode launch preserves archived reviews but does not transfer them to a typed binding`() async throws {
  let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"2","modifiers":["fn"]}]}}"#
  let verb = "space.desktop"
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let source = desktopSource(operation: "launch", paired: true, trigger: trigger, verb: verb)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let result = try await approveDesktop(url: url, operation: "launch", paired: true, trigger: trigger, verb: verb)
  var file = try #require(result?.0.file)
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let row = file.configurations[0].groups[0].workflows[0]
  var marker = try #require(row.importedKeyboardRoute)
  let launch = try #require(marker.modeLaunch)
  let archived = try #require(row.trigger?.source)
  let bytes = try JSONEncoder().encode([archived] + row.commands.compactMap(\.keyboardReviewSource))
  let digest = Data(SHA256.hash(data: bytes))
  #expect(digest != launch.digest)
  marker.modeLaunch = .init(
    ownerID: launch.ownerID, action: launch.action, output: launch.output, applications: launch.applications,
    digest: digest,
  )
  file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = marker
  #expect(file.approvedImportedKeyboardRoutes(layout: layout)["conditional"] == marker)
  file.configurations[0].groups[0].workflows[0].trigger = nil
  file.configurations[0].groups[0].workflows[0].keyboardBinding = .init(
    shortcuts: [.init(key: "2", modifiers: [.function])], allowRepeat: false,
  )
  #expect(file.approvedImportedKeyboardRoutes(layout: layout)["conditional"] == nil)
  file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = row.importedKeyboardRoute
  #expect(file.approvedImportedKeyboardRoutes(layout: layout)["conditional"]?.modeLaunch == launch)
  file.configurations[0].groups[0].workflows[0].keyboardBinding?.shortcuts[0].id = "changed"
  #expect(file.approvedImportedKeyboardRoutes(layout: layout)["conditional"] == nil)
}

private func desktopSource(operation: String, paired: Bool, trigger: String, verb: String) -> String {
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
  return #"""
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
}

@MainActor private func approveDesktop(
  url: URL, operation: String, paired: Bool, trigger: String, verb: String,
) async throws -> (ConfigurationDocument, [String: ConfigurationFile.ImportedKeyboardRoute])? {
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
  var file = try #require(imported.document.file)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let digest = file.configurations[0].groups[1].workflows[0].commands[0].keyboardScriptDigest
  #expect(file.configurations[0].groups[1].workflows[0].importedKeyboardRoute == nil)
  if operation == "later" { file.configurations[0].groups[2].workflows[0].trigger = .init(trigger) }
  if operation == "disabled" { file.configurations[0].groups[1].workflows[0].isEnabled = false }
  if operation == "repeat" {
    file.configurations[0].groups[1].workflows[0].trigger = .init(trigger.replacingOccurrences(
      of: "false",
      with: "true",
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
    return nil
  }
  try verifyDesktopReview(file, layout: layout, routes: routes, paired: paired, digest: #require(digest))
  return (approved, routes)
}

@MainActor private func verifyDesktopReview(
  _ file: ConfigurationFile, layout: KeyCodeSystem.Layout.ShortcutLookup,
  routes: [String: ConfigurationFile.ImportedKeyboardRoute], paired: Bool, digest: Data,
) throws {
  let route = try #require(routes["desktop"])
  #expect(route.desktopFallback?.inactiveModeID == "m")
  #expect(file.configurations[0].preferredImportedKeyboardGroupIDs == nil)
  let row = file.configurations[0].groups[1].workflows[0].commands[0]
  #expect(row.legacyPayload == nil && row.keyboardScriptDigest == digest)
  #expect(file.activationReview()
    .keyboardOnlyWorkflows
    .map(\.id) == (paired ? ["conditional", "desktop"] : ["desktop"]))
  if paired {
    #expect(routes["conditional"]?.modeLaunch?.ownerID == "desktop")
    var changed = file
    changed.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = .init("{}")
    let remaining = changed.approvedImportedKeyboardRoutes(layout: layout)
    #expect(remaining["conditional"] == nil && remaining["desktop"] == route)
  }
  var stale = file
  stale.configurations[0].groups[1].workflows[0].commands[0].keyboardScriptDigest = Data()
  #expect(stale.approvedImportedKeyboardRoutes(layout: layout)["desktop"] == nil)
  stale = file
  stale.configurations[0].groups[0].workflows[0].isEnabled = false
  #expect(stale.approvedImportedKeyboardRoutes(layout: layout)["desktop"] == nil)
}

@MainActor private final class DesktopFallback {
  let operation: String
  let paired: Bool
  let app: NSRunningApplication
  init(operation: String, paired: Bool, app: NSRunningApplication) {
    self.operation = operation
    self.paired = paired
    self.app = app
  }

  var actions: [String] = []
  var secure = false
  var completed = false
  func makeHost(_ routes: [String: ConfigurationFile.ImportedKeyboardRoute]) -> ModeLaunchHost {
    var processes: [GuardedApplicationLaunch.Process] = []
    let path = URL(fileURLWithPath: "/Applications/Test.app", isDirectory: true)
    let executable = path.appendingPathComponent("Contents/MacOS/Test")
    return ModeLaunchHost(registrations: { id in
      [.init(url: path, info: ["CFBundleIdentifier": id], executable: executable)]
    }, running: { _ in processes }, tap: { [self] key, target, _ in
      #expect(key == routes["conditional"]?.modeLaunch?.output && target == app)
      actions.append("tap")
      if operation == "secure" { secure = true }
    }, open: { [self] url, activates, _ in
      #expect(url == path && !activates)
      actions.append("open")
      if operation == "timeout" { return nil }
      let process = GuardedApplicationLaunch.Process(
        pid: 123,
        launched: Date(),
        identifier: "example.test",
        wrapper: path,
        executable: executable,
      )
      processes.append(process)
      return process
    })
  }

  func verify(
    _ approved: ConfigurationDocument, routes: [String: ConfigurationFile.ImportedKeyboardRoute], verb: String,
  ) async throws {
    let host = makeHost(routes)
    let runner = ServiceRunner(
      frontmostApplication: { [self] in app },
      hasAccessibility: { true },
      canPost: { true },
      secureInput: { [self] in secure },
      modeHost: host,
      recordAction: { [self] in
        switch $0 {
        case .space(.desktop(2)): actions.append("space.desktop")
        case .moveWindowToDesktop(2): actions.append("window.move.to-desktop")
        default: Issue.record("Unexpected action")
        }
      },
      openEditor: { Issue.record("Unexpected editor") },
    )
    let activeRunner = ServiceRunner(
      frontmostApplication: { [self] in app },
      hasAccessibility: { true },
      canPost: { true },
      secureInput: { [self] in secure },
      modeHost: host,
      openEditor: { Issue.record("Unexpected editor") },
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
    let route = try #require(routes["desktop"])
    try await deliver(keyboard, tap: tap, runners: (runner, activeRunner), approved: approved, route: route)
    await verifyActions(verb)
  }

  func deliver(
    _ keyboard: KeyboardActivation, tap: MachPortSystem.EventTap.Context,
    runners: (ServiceRunner, ServiceRunner),
    approved: ConfigurationDocument, route: ConfigurationFile.ImportedKeyboardRoute,
  ) async throws {
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    let (runner, activeRunner) = runners
    var modes = runner.legacyUserModes
    let key = LegacyUserModeState.Key(configurationID: "c", modeID: "m")
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected unconditional dispatch") },
      runMatchedMenu: { [self] id, target in
        let expected: ServiceIPC.RunOutcome = id == "desktop" || operation == "launch" ? .succeeded : .noOp
        let executor = id == "conditional" ? activeRunner : runner
        do { #expect(try await executor.run(id, origin: origin, matchedApplication: target) == expected) } catch {
          Issue.record(error)
        }
        completed = true
      },
      modeActivation: { modes.generation($0, enabled: $1) },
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
  }

  func verifyActions(_ verb: String) async {
    if paired {
      let tail = operation == "queued" ? [] : operation == "secure" ? ["tap"] : ["tap", "tap", "open"]
      #expect(actions == [verb] + tail)
      return
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while !completed, ContinuousClock.now < deadline { await Task.yield() }
    #expect(completed && actions == [verb])
  }
}
