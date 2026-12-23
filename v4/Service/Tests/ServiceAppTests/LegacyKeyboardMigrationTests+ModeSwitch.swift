import AppKit
import Carbon
import Commands
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
@testable import WindowFeature
import WorkflowRuntime

extension LegacyKeyboardMigrationTests {
  @Test(arguments: [
    "fresh", "opaque", "upgraded", "repeat", "same", "missing", "duplicate", "enabled", "last", "serial", "unknown",
    "fish",
  ])
  func `reviewed mode switch uses session IDs and later untimed owners`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let branch = space + #",{"key":"p"},"#
    let source = modeSwitchSource(branch: branch, scenario: scenario)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    if scenario == "fresh" {
      let commands = file.configurations[0].groups[0].workflows[1].commands
      #expect(commands[0].editableUserMode?.action == .toggle && commands[0].editableUserMode?.modeID == "a")
      #expect(commands[1].editableUserMode?.action == .disable && commands[1].editableUserMode?.modeID == "b")
    }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    if scenario == "fish" { file = try file.withholdingIncompleteWorkflows(layout: layout) }
    if scenario == "opaque" || scenario == "upgraded" {
      let saved = file.configurations[0].groups[0].workflows[1].commands[0]
      file.configurations[0].groups[0].workflows[1].commands[0] = .init(
        id: saved.id, name: saved.name, isEnabled: true, kind: "builtInCommand",
        content: .unsupported, legacyPayload: .init(modeToggle(scenario)),
      )
    }
    if scenario == "upgraded" {
      let data = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
      file = try #require(ConfigurationReader.parse(data).file)
      let workflow = file.configurations[0].groups[0].workflows[1]
      #expect(workflow.commands[0].editableUserMode?.action == .toggle)
      #expect(workflow.importedKeyboardRoute == nil && file.requiresActivationReview)
      #expect(!file.executionSupport(for: workflow).isRunnable && !workflow.hasOnlyRepeatableCommands)
      #expect(try await ConfigurationWriter.prepareNativeUpgrade(data, layout: layout) == data)
    }
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if scenario == "fresh" { try file.importOriginalKeyboardTriggers(in: "conditional", layout: layout) }
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
      .document
    file = try #require(approved.file)
    let route = file.approvedImportedKeyboardRoutes(layout: layout)["switch"]
    guard ["fresh", "opaque", "upgraded", "fish"].contains(scenario) else {
      #expect(route == nil)
      return
    }

    try await verifyReviewedModeSwitch(
      layout: layout, scenario: scenario, app: app, approved: approved, route: route,
    )
  }

  private func modeToggle(_ scenario: String) -> String {
    #"""
    {"builtInCommand":{"kind":{"userMode":{"action":"toggle","mode":{"id":"a","name":"Old","isEnabled":true}}},\#
    "meta":{"id":"toggle","enabled":true,"notification":"\#(scenario == "unknown" ? "other" : "capsule")",\#
    "name":"First"}}}
    """#
  }

  private func modeSwitchSource(branch: String, scenario: String) -> String {
    let action = modeToggle(scenario)
    let disable = #"""
    {"builtInCommand":{"kind":{"userMode":{"action":"disable","mode":{"id":"\#(scenario == "same" ? "a" : "b")",\#
    "name":"Second","isEnabled":false}}},"meta":{"id":"off","enabled":true,"name":"Off"}}}
    """#
    let disabled = scenario == "fish" ? #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"#!/opt/homebrew/bin/fish\necho $value"}},
    "meta":{"id":"extra","name":"Other","enabled":false}}}
    """# : #"{"futureCommand":{"meta":{"id":"extra","name":"Other","enabled":\#(scenario == "enabled")}}}"#
    let change = row(
      "switch",
      branch + #"{"key":"s"}"#,
      command: [action, disable, disabled].joined(separator: ","),
      options: #""holdDuration":0.1,"allowRepeat":\#(scenario == "repeat"),"#,
    )
    .replacingOccurrences(
      of: #""name":"Open""#,
      with: #""name":"Open","execution":"\#(scenario == "serial" ? "serial" : "concurrent")""#,
    )
    let other = row("owner", branch + #"{"key":"g"}"#, options: #""allowRepeat":false,"#)
    let a = #"{"id":"a","name":"Renamed","isEnabled":true}"#
    let b = #"{"id":"b","name":"Second","isEnabled":true}"#
    let definitions = scenario == "missing" ? [a] : scenario == "duplicate" ? [a, b, b] : [a, b]
    let enable = #"""
    {"id":"enable","name":"Enable","commands":[{"builtInCommand":{"kind":{"userMode":{"action":"enable",\#
    "mode":\#(b)}},"meta":{"id":"on","name":"Enable","enabled":true}}}]}
    """#
    let rows = [row("root", space + #",{"key":"n"}"#)] + (scenario == "last" ? [other, change] : [change, other]) +
      [enable]
    let pair = """
    ,{"id":"conditional","name":"Conditional","userModes":[\(a)],"workflows":[
      {"id":"pair","name":"Keys","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,\
    "shortcuts":[{"key":"7","modifiers":["fn"]}]}},
       "commands":[
         {"futureCommand":{"meta":{"id":"before","name":"Before","enabled":false}}},
         {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a","modifiers":["$",\
    "^","~","@"]}]}}},"meta":{"id":"first","name":"First","enabled":true}}},
         {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a","modifiers":["$",\
    "^","~","@"]}]}}},"meta":{"id":"second","name":"Second","enabled":true}}},
         {"futureCommand":{"meta":{"id":"after","name":"After","enabled":false}}}
       ]} ]}
    """
    return #"""
    [{"id":"c","name":"Config","userModes":[\#(definitions.joined(separator: ","))],"groups":[{"id":"g",\#
    "name":"Group","workflows":[\#(rows.joined(separator: ","))]}\#(scenario == "fresh" ? pair : "")]}]
    """#
  }

  private func verifyReviewedModeSwitch(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    scenario: String,
    app: NSRunningApplication,
    approved: ConfigurationDocument,
    route: ConfigurationFile.ImportedKeyboardRoute?,
  ) async throws {
    var file = try #require(approved.file)
    let keys = try #require(route?.keys)
    #expect(route?.modeSwitch?.toggleID == "a" && route?.modeSwitch?.disableID == "b")
    var events: [SavedCommandNotification.Event] = []
    var posted: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      presentNotification: { id, event in
        #expect(id == "toggle")
        events.append(event)
        return true
      }, postKeyboardSequence: { command, _, target in
        #expect(target == app)
        posted.append(command.meta.id)
        return true
      },
      openEditor: { Issue.record("Unexpected editor") },
    )
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping(); runner.stop() }
    runner.loadConfiguration(approved)
    try await enableInitialMode(file: file, runner: runner, scenario: scenario)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    if scenario == "fresh" { #expect(try await runner.run("pair", origin: origin, matchedApplication: app) == .noOp) }
    bindModeSwitch(
      runner: runner,
      keyboard: keyboard,
      origin: origin,
      approved: approved,
    )
    try sendModeSwitchKeys(keys: keys, tap: tap)
    let deadline = ContinuousClock.now + .seconds(1)
    while events.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(runner.legacyUserModes.enabledModes == [.init(configurationID: "c", modeID: "a")])
    #expect(events == [.success("First: ✅")])
    if scenario == "fresh" {
      #expect(try await runner.run("pair", origin: origin, matchedApplication: app) == .succeeded)
      #expect(posted == ["first", "second"])
    }
    #expect(try await runner.run("switch", origin: origin, matchedApplication: app) == .succeeded)
    #expect(runner.legacyUserModes.enabledModes.isEmpty)
    if scenario == "fresh" {
      #expect(try await runner.run("pair", origin: origin, matchedApplication: app) == .noOp)
      #expect(posted == ["first", "second"])
    }
    #expect(events == [.success("First: ✅"), .success("First: ⏸️")])
    try invalidateModeSwitch(&file, scenario: scenario)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["switch"] == nil)
  }

  private func invalidateModeSwitch(_ file: inout ConfigurationFile, scenario: String) throws {
    if scenario == "opaque" {
      file.configurations[0].groups[0].workflows[1].commands[0].legacyPayload = nil
      return
    }
    try file.setUserMode(
      at: .init(configurationID: "c", groupID: "g", workflowID: "switch"),
      commandID: "toggle", action: .enable, modeID: "a",
    )
    #expect(file.requiresActivationReview)
    file.requiresActivationReview = false
  }

  private func sendModeSwitchKeys(
    keys: [ConfigurationFile.ImportedKeyboardRoute.Key],
    tap: MachPortSystem.EventTap.Context,
  ) throws {
    for key in keys {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      for (type, repeating) in [(CGEventType.keyDown, 0), (.keyDown, 1), (.keyUp, 0)] {
        event.type = type
        event.setIntegerValueField(.keyboardEventAutorepeat, value: Int64(repeating))
        #expect(tap.deliver(type: type, event: event) == nil)
      }
    }
  }

  @Test(arguments: [
    "success",
    "unowned",
    "repeat",
    "wrongProperty",
    "missing",
    "menuMiss",
    "focus",
    "secure",
    "changed",
  ])
  func `timed menu presses only a newly selected tab button`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let (file, route) = try await reviewTabMenu(app: app, scenario: scenario)
    if ["unowned", "repeat", "wrongProperty"].contains(scenario) {
      #expect(route == nil)
      return
    }
    #expect(route?.sheetHandoff?.tabTitle == "Sample" && route?.prefixHoldMilliseconds == 57 && route?
      .dispatchesRepeat == nil)
    var events: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { scenario == "focus" && events.last == "menu" ? nil : app },
      hasAccessibility: { true },
      captureTab: { target, window, title in
        #expect(target == app && window == 42 && title == "Sample")
        events.append("capture")
        if scenario == "missing" { return nil }
        return { value in events.append(value); return scenario != "changed" }
      },
      pressSheetButton: { _, _, _ in Issue.record("Sheet fallback"); return false },
      pickOriginalMenuBar: { _, _ in events.append("menu"); return scenario != "menuMiss" },
      secureInput: { scenario == "secure" && events.last == "menu" },
      openEditor: { Issue.record("Unexpected editor") },
    )
    defer { runner.stop() }
    let document = try ConfigurationReader.parse(JSONEncoder().encode(file))
    runner.loadConfiguration(document)
    if scenario == "success" {
      try await sendTabMenu(app: app, runner: runner, document: document, route: route, events: { events })
      return
    }
    let result = try? await runner.run(
      "tab",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
      matchedWindowID: 42,
    )
    #expect(result != .succeeded)
    #expect(events == (scenario == "missing" ? ["capture"] : scenario == "changed" ? ["capture", "menu", "Filter"] : [
      "capture",
      "menu",
    ]))
  }

  private func tabMenuDraft(
    app: NSRunningApplication,
    menu: String,
    scenario: String,
  ) async throws -> ConfigurationWriter.LegacyImport {
    let button = #"""
    {"uiElementCommand":{"meta":{"id":"b","name":"","enabled":true},"predicates":[{"id":"p","kind":"*",\#
    "compare":{"equals":{}},"properties":["\#(scenario == "wrongProperty" ? "identifier" : "title")"],\#
    "value":"Filter"}]}}
    """#
    let delay = #""holdDuration":0.05,"#
    let tab = row(
      "tab",
      space + #",{"key":"e"}"#,
      command: menu + "," + button,
      options: delay + (scenario == "repeat" ? #""allowRepeat":true,"# : ""),
    )
    .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"serial""#)
    return try await imported([
      row("owner", space + #",{"key":"p","modifiers":["r$"]}"#, command: menu, options: delay), tab,
      row("one", space + #",{"key":"g"}"#), row("two", space + #",{"key":"k"}"#),
    ], bundle: app.bundleIdentifier)
  }

  private func tabMenuFile(
    draft: ConfigurationWriter.LegacyImport,
  ) throws -> ConfigurationFile {
    var file = try #require(draft.document.file)
    let globals = Array(file.configurations[0].groups[0].workflows.suffix(2))
    file.configurations[0].groups[0].workflows.removeLast(2)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals,
    ))
    return file
  }

  private func enableInitialMode(
    file: ConfigurationFile,
    runner: ServiceRunner,
    scenario: String,
  ) async throws {
    #expect(runner.legacyUserModes.enabledModes.isEmpty)
    if scenario == "opaque" || scenario == "upgraded" {
      #expect(file.activationReview().keyboardOnlyWorkflows.contains { $0.id == "switch" })
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("switch") }
    }
    #expect(try await runner.run("enable") == .succeeded)
    #expect(runner.legacyUserModes.enabledModes == [.init(configurationID: "c", modeID: "b")])
  }

  private func bindModeSwitch(
    runner: ServiceRunner,
    keyboard: KeyboardActivation,
    origin: WorkflowRuntime.Origin,
    approved: ConfigurationDocument,
  ) {
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing captured target") },
      runMatchedMenu: { id, target in
        do {
          _ = try await runner.run(id, origin: origin, matchedApplication: target)
        } catch { Issue.record(error) }
      },
    )
  }

  private func reviewTabMenu(
    app: NSRunningApplication,
    scenario: String,
  ) async throws -> (ConfigurationFile, ConfigurationFile.ImportedKeyboardRoute?) {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"","enabled":true},"tokens":[{"menuItem":{"name":"View"}},\#
    {"menuItem":{"name":"Panels"}},{"menuItem":{"name":"Sample"}}]}}
    """#
    let draft = try await tabMenuDraft(app: app, menu: menu, scenario: scenario)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try tabMenuFile(draft: draft)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if scenario == "unowned" { file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = nil }
    file.requiresActivationReview = false
    let route = file.approvedImportedKeyboardRoutes(layout: layout)["tab"]
    return (file, route)
  }

  private func sendTabMenu(
    app: NSRunningApplication,
    runner: ServiceRunner,
    document: ConfigurationDocument,
    route: ConfigurationFile.ImportedKeyboardRoute?,
    events: () -> [String],
  ) async throws {
    let (input, sink) = try playbackKeyboard(app, buttonWindow: { _ in 42 })
    defer { input.stop(); input.stopRemapping() }
    input.replace(
      from: document,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected fallback") },
      runMatchedMenu: { _, _ in Issue.record("Unexpected menu") },
      runWindow: { id, target, window in
        let result = try? await runner.run(
          id,
          origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
          matchedApplication: target,
          matchedWindowID: window,
        )
        #expect(result == .succeeded)
      },
    )
    let keys = try #require(route?.keys)
    for (index, key) in keys.enumerated() {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(sink.deliver(type: .keyDown, event: event) == nil)
      if index == 0 { try await Task.sleep(for: .milliseconds(80)) }
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while events().last != "Filter", ContinuousClock.now < deadline { await Task.yield() }
    #expect(events() == ["capture", "menu", "Filter"])
  }
}
