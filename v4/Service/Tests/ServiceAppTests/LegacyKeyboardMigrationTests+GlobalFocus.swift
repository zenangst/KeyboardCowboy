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
  @Test(arguments: [false, true], [2, 3])
  func `global Fn focus observes a plain incoming path and excludes scoped continuations`(
    timed: Bool,
    length: Int,
  ) async throws {
    let app = try injectedKeyboardTarget()
    let key = #"{"key":"i","modifiers":["fn"]}"#
    let focus = #"""
    {"windowFocusCommand":{"kind":"moveFocusToNextWindowLowerLeftQuarter","meta":{"id":"step","enabled":true,\#
    "name":"Focus"}}}
    """#
    let blocked = #"{"futureCommand":{}}"#
    let draft = try await imported([
      row("focus", key, command: focus),
      row(
        "globalPath",
        space + (length == 3 ? #",{"key":"n","modifiers":["fn"]},"# : ",") + key,
        command: blocked,
        options: timed ? #""holdDuration":0.05,"# : "",
      ),
      row("localPath", #"{"key":"j","modifiers":["fn"]},"# + key, command: blocked),
    ])
    var file = try #require(draft.document.file)
    let globals = Array(file.configurations[0].groups[0].workflows.prefix(2))
    file.configurations[0].groups[0].workflows.removeFirst(2)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals,
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    await file.migrateLegacyKeyboardTriggers()
    #expect(file.configurations[0].groups[1].workflows[0].importedKeyboardRoute == nil)
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = false
    let route = file.approvedImportedKeyboardRoutes(layout: layout)["focus"]
    if timed {
      #expect(route == nil)
      return
    }
    #expect(route?.excludedBundleIdentifiers == [scope])
    try await verifyGlobalFocusPlayback(file: file, route: #require(route), app: app, length: length)
  }

  private func verifyGlobalFocusPlayback(
    file: ConfigurationFile,
    route: ConfigurationFile.ImportedKeyboardRoute,
    app: NSRunningApplication,
    length: Int,
  ) async throws {
    let path = try #require(route.guardedIncomingPaths?.first)
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var delivered: [String] = []
    try keyboard.replace(
      from: ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, _ in delivered.append(id) },
    )
    try #require(path.count == length)
    for (index, stroke) in (path + [path[length - 1]]).enumerated() {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true))
      event.flags = .init(rawValue: stroke.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect((tap.deliver(type: .keyDown, event: event) == nil) == (index == length))
      event.type = .keyUp
      _ = tap.deliver(type: .keyUp, event: event)
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(delivered == ["focus"])
  }

  @Test(arguments: ["review", "switcher", "duplicate", "timed", "return", "repeat", "incoming"])
  func `global Fn menu and key pairs reserve siblings without overriding scoped roots`(scenario: String) async throws {
    let root = #"{"key":"j","modifiers":["fn"]}"#
    let draft = try await globalMenuDraft(scenario: scenario)
    var file = try #require(draft.document.file)
    let count = scenario == "incoming" ? 4 : 3
    let globals = Array(file.configurations[0].groups[0].workflows.prefix(count))
    file.configurations[0].groups[0].workflows.removeFirst(count)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals,
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = false
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    guard scenario == "review" || scenario == "switcher" else {
      #expect(routes["menu"] == nil && routes["key"] == nil && routes["reserved"] == nil)
      return
    }

    if scenario == "switcher" {
      try await verifyGlobalSwitcher(.init(
        file: file,
        layout: layout,
        routes: routes,
        rules: rules,
        root: root,
      ))
    }
    try verifyGlobalMenuPairs(routes: routes, rules: rules, scenario: scenario)
  }

  private var globalSwitcherPayload: String {
    #"""
    {"builtInCommand":{"kind":{"windowSwitcher":{}},"meta":{"id":"pickWindow","enabled":true,"name":"Choose"}}}
    """#
  }

  private func globalMenuDraft(scenario: String) async throws -> ConfigurationWriter.LegacyImport {
    let root = #"{"key":"j","modifiers":["fn"]}"#
    let menuKey = #"{"key":"k","modifiers":["fn"]}"#
    let outputKey = #"{"key":"l","modifiers":["fn"]}"#
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"pick","name":"","enabled":true},"tokens":[{"menuItem":{"name":"View"}},\#
    {"menuItem":{"name":"Show"}}]}}
    """#
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,\#
    "keyboardShortcuts":[{"key":"\#(scenario == "return" ? "↩" : "a")","modifiers":["@"]}]}}},"meta":{"id":"keys",\#
    "enabled":true,"name":"Playback"}}}
    """#
    let blocked = #"{"futureCommand":{}}"#
    return try await imported([
      row("menu", root + "," + menuKey, command: menu),
      row(
        "key",
        root + "," + outputKey,
        command: output,
        options: scenario == "repeat" ? "" : #""allowRepeat":false,"#,
      ),
      row(
        "reserved",
        root + "," + (scenario == "duplicate" ? menuKey : root),
        command: scenario == "review" ? blocked : globalSwitcherPayload,
        options: scenario == "timed" ? #""holdDuration":0.1,"# : #""allowRepeat":false,"#,
      )
      .replacingOccurrences(of: #""id":"reserved""#, with: #""id":"reserved","execution":"serial""#),
      row("incoming", space + "," + root, command: blocked),
    ])
  }

  private struct GlobalSwitcherContext {
    let file: ConfigurationFile
    let layout: KeyCodeSystem.Layout.LegacyShortcutLookup
    let routes: [String: ConfigurationFile.ImportedKeyboardRoute]
    let rules: [KeyboardTriggers.Rule]
    let root: String
  }

  private func verifyGlobalSwitcher(_ context: GlobalSwitcherContext) async throws {
    let file = context.file
    let layout = context.layout
    let routes = context.routes
    let rules = context.rules
    let root = context.root
    let route = try #require(routes["reserved"])
    #expect(route.windowSwitcherDigest != nil && route.dispatchesRepeat == nil)
    #expect(rules.contains { $0.workflowID == "reserved" && $0.requiresOwnedPrefix && !$0.allowRepeat })
    try await verifySwitcherDispatch(file: file, layout: layout, root: root)
  }

  private func verifySwitcherDispatch(
    file: ConfigurationFile,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    root: String,
  ) async throws {
    let freshCommand = try #require(file.configurations[0].groups[1].workflows[2].commands.first)
    #expect(freshCommand.editableKeyboardPanel == .windowSwitcher && freshCommand.legacyPayload == nil)
    var unowned = file
    unowned.configurations[0].groups[1].workflows[0].importedKeyboardRoute = nil
    #expect(unowned.approvedImportedKeyboardRoutes(layout: layout)["reserved"] == nil)
    var changed = file
    changed.configurations[0].groups[1].workflows[2]
      .trigger = .init(#"{"keyboardShortcuts":{"allowRepeat":true,"shortcuts":[\#(root),\#(root)]}}"#)
    #expect(changed.legacyKeyboardRoutes(layout: layout, requireMarker: false)["reserved"] == nil)
    changed = file
    var metadata = try #require(freshCommand.content.commandMetadata)
    metadata.name = "Changed"
    changed.configurations[0].groups[1].workflows[2].commands[0] = .init(
      id: freshCommand.id, name: freshCommand.name, isEnabled: true, kind: freshCommand.kind,
      content: freshCommand.content.replacingMetadata(metadata),
    )
    #expect(changed.approvedImportedKeyboardRoutes(layout: layout)["reserved"] == nil)
    let app = try injectedKeyboardTarget()
    var presentations = 0
    var current: (() -> Bool)?
    var secure = true
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      secureInput: { secure },
      presentSwitcher: { source, check in
        #expect(source == app && check())
        presentations += 1
        current = check
        return nil
      },
      openEditor: {},
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("reserved") }
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    #expect(try await runner.run("reserved", origin: origin, matchedApplication: app) == .noOp)
    secure = false
    #expect(try await runner.run("reserved", origin: origin, matchedApplication: app) == .succeeded)
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(changed)))
    #expect(current?() == false)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("reserved", origin: origin, matchedApplication: app)
    }
    #expect(presentations == 1)
  }

  private func verifyGlobalMenuPairs(
    routes: [String: ConfigurationFile.ImportedKeyboardRoute],
    rules: [KeyboardTriggers.Rule],
    scenario: String,
  ) throws {
    let pick = try #require(routes["menu"])
    let key = try #require(routes["key"])
    #expect(pick.dispatchesRepeat == true && key.dispatchesRepeat == nil && key.guardedSharedPlayback == true)
    let first = pick.keys[0].signature
    for terminal in [first, pick.keys[1].signature, key.keys[1].signature] {
      var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
      #expect(session.receive(first, at: .zero, frontmostBundleIdentifier: scope) == .noMatch)
      #expect(session.receive(first, at: .milliseconds(1), frontmostBundleIdentifier: "other") == .partial)
      _ = session.release(keyCode: first.keyCode)
      let match = session.receive(terminal, at: .milliseconds(2), frontmostBundleIdentifier: "other")
      #expect(match ==
        (terminal == first ? (scenario == "switcher" ? .exact("reserved") : .unavailable) :
          .exact(terminal == pick.keys[1].signature ? "menu" : "key")))
    }
  }

  @Test(arguments: ["ö", "ä"])
  func `disabled menu preserves scoped playback only on a resolving layout`(label: String) async throws {
    let commands = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"","enabled":false},"tokens":[{"menuItem":{"name":"View"}}]}},\#
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(label)",\#
    "modifiers":["r@"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let chord = #"{"key":"8","modifiers":["~","@"]}"#
    let draft = try await imported([row("play", chord, command: commands)])
    var file = try #require(draft.document.file)
    let saved = file.configurations[0].groups[0].workflows[0]
    let swedish = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.Swedish").legacyShortcutLookup()
    let us = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    #expect(saved.importedKeyboardRoute == nil)
    #expect(file.legacyKeyboardRoutes(layout: us, requireMarker: false)["play"] == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: swedish)
    #expect(file.requiresActivationReview)
    file.requiresActivationReview = false
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: swedish)["play"])
    #expect(route.usesPlaybackEdges && route.replacement == nil && route.allowedBundles == [scope])
    #expect(route.generatedKeyboardSequence?.layoutPlayback?.keys.first?.label == label)
    #expect(file.approvedImportedKeyboardRoutes(layout: us)["play"] == nil)
    let reviewed = file.configurations[0].groups[0].workflows[0]
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    #expect(try encoder.encode(reviewed.commands) == encoder.encode(saved.commands))
    #expect(reviewed.commands.allSatisfy { $0.legacyPayload == nil })
    #expect(reviewed.trigger?.source == saved.trigger?.source)
  }

  @Test(arguments: [false, true])
  func `playback with a disabled sibling requires an isolated modified chord`(scoped: Bool) async throws {
    let app = try injectedKeyboardTarget()
    let disabled = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"","enabled":false},"tokens":[{"menuItem":{"name":"View"}}]}},
    """#
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a",\#
    "modifiers":["@"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let chord = #"{"key":"j","modifiers":["^"]}"#
    let draft = try await imported([
      row("play", chord, command: disabled + output),
      row(
        "submit",
        #"{"key":"k","modifiers":["^"]}"#,
        command: disabled + output.replacingOccurrences(of: #""a""#, with: #""↩""#),
      ),
      row("bare", #"{"key":"b"}"#, command: disabled + output),
      row("other", space + "," + chord),
    ], bundle: app.bundleIdentifier)
    try verifyIsolatedPlayback(app: app, draft: draft, scoped: scoped)
  }

  private func verifyIsolatedPlayback(
    app: NSRunningApplication,
    draft: ConfigurationWriter.LegacyImport,
    scoped: Bool,
  ) throws {
    var file = try #require(draft.document.file)
    if !scoped { file.configurations[0].groups[0].rule = nil }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["play"] == nil)
    file.configurations[0].groups[0].workflows.removeLast()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["play"]?.usesPlaybackEdges == true && routes["play"]?.replacement == nil)
    #expect(routes["submit"] == nil && routes["bare"] == nil)
    var posted: [CGEvent] = []
    let (keyboard, tap) = try playbackKeyboard(app) { posted.append($0) }
    defer { keyboard.stop(); keyboard.stopRemapping() }
    let approved = try ConfigurationReader.parse(JSONEncoder().encode(file))
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected queued playback") },
    )
    let key = try #require(routes["play"]?.keys.first)
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    event.type = .keyUp
    #expect(tap.deliver(type: .keyUp, event: event) == nil)
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyUp])
    #expect(posted.map { $0.getIntegerValueField(.keyboardEventAutorepeat) } == [0, 1, 0])
    #expect(posted
      .allSatisfy { $0.flags.contains(.maskCommand) && $0.getIntegerValueField(.keyboardEventKeycode) == kVK_ANSI_A })
    try file.setCommandEnabled(
      true,
      commandID: "menu",
      at: .init(configurationID: "c", groupID: "g", workflowID: "play"),
    )
    file.requiresActivationReview = false
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["play"] == nil)
  }
}
