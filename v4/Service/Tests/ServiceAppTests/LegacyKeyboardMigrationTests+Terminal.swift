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
  @Test(arguments: [false, true], ["tap", "hold", "failure", "cancel", "incoming"])
  func `last application owns the terminal release only after a successful press`(
    double: Bool,
    scenario: String,
  ) async throws {
    let app = try injectedKeyboardTarget()
    var file = try await lastApplicationFile(app: app, double: double, scenario: scenario)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    if scenario == "incoming" {
      #expect(routes["last"] == nil)
      return
    }
    let route = try #require(routes["last"])
    #expect(route.peeksLastApplication && route.dispatchesRepeat == nil)
    let (input, sink) = try playbackKeyboard(app)
    defer { input.stop(); input.stopRemapping() }
    var calls: [String] = []
    try input.replace(
      from: ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in Issue.record("Ordinary peek release") },
      switchLastApp: { id, source, expected in
        #expect(id == "last")
        calls.append(expected == nil ? "press" : "return")
        return scenario == "failure" ? nil : .init(target: source, previous: source)
      },
      run: { _, _ in Issue.record("Manual fallback") },
    )
    func send(_ type: CGEventType, _ time: UInt64, repeated: Bool = false) throws {
      let event = try #require(CGEvent(
        keyboardEventSource: nil,
        virtualKey: route.keys[0].code,
        keyDown: type == .keyDown,
      ))
      event.flags = .init(rawValue: route.keys[0].flags)
      event.timestamp = time * 1_000_000
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
      #expect(sink.deliver(type: type, event: event) == nil)
    }
    if double { try send(.keyDown, 1); try send(.keyUp, 5) }
    try send(.keyDown, 10)
    try send(.keyDown, 110, repeated: true)
    if scenario == "cancel" { input.cancelPeek() }
    try send(.keyUp, scenario == "tap" ? 510 : 511)
    let deadline = ContinuousClock.now + .seconds(1)
    let expected = scenario == "cancel" ? [] : scenario == "hold" ? ["press", "return"] : ["press"]
    while calls.count < expected.count, ContinuousClock.now < deadline { await Task.yield() }
    #expect(calls == expected)
  }

  private func lastApplicationFile(
    app: NSRunningApplication,
    double: Bool,
    scenario: String,
  ) async throws -> ConfigurationFile {
    let key = #"{"key":"a","modifiers":["fn"]}"#
    let system = #"""
    {"systemCommand":{"kind":"activateLastApplication","meta":{"id":"effect","name":"Effect","enabled":true}}}
    """#
    var rows = [row(
      "last",
      double ? key + "," + key : key,
      command: system,
      options: double ? "" : #""allowRepeat":false,"#,
    )]
    if scenario == "incoming" { rows.append(row("incoming", space + "," + key, command: #"{"futureCommand":{}}"#)) }
    if double { rows += [row("one", key + #",{"key":"b"}"#), row("two", key + #",{"key":"c"}"#)] }
    let draft = try await imported(rows, bundle: double ? app.bundleIdentifier : nil)
    var file = try #require(draft.document.file)
    if double {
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
    } else { file.configurations[0].groups[0].rule = nil }
    return file
  }

  @Test(arguments: ["exact", "sibling", "incoming", "peek"])
  func `scoped system presses respect global Fn exclusions`(scenario: String) async throws {
    let action = scenario == "peek" ? "activateLastApplication" : "missionControl"
    let system = #"{"systemCommand":{"kind":"\#(action)","meta":{"id":"effect","name":"Effect","enabled":true}}}"#
    let first = space + #",{"key":"a"}"#
    var rows = [row("system", space, command: system)]
    if scenario == "sibling" { rows.append(row("other", first, command: #"{"futureCommand":{}}"#)) }
    if scenario == "incoming" { rows.append(row(
      "incoming",
      #"{"key":"t","modifiers":["fn"]},"# + space,
      command: #"{"futureCommand":{}}"#,
    )) }
    rows += [row("one", first), row("two", space + #",{"key":"b"}"#)]
    let draft = try await imported(rows)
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
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = false
    let before = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(before["system"] == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    guard scenario == "exact" else {
      #expect(routes["system"] == nil)
      return
    }

    let route = try #require(routes["system"])
    #expect(route.overridesFunctionPrefix == true && route.dispatchesRepeat == nil && route.allowedBundles == [scope])
    #expect(routes.filter { $0.key != "system" } == before)
    #expect(before.count == 2 && before.values.allSatisfy { !$0.matchesScope(scope) })
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    let root = route.keys[0].signature
    #expect(session.keyDown(root, isRepeat: false, bundle: "org.example.Other").match == .noMatch)
    #expect(session.keyDown(root, isRepeat: false, bundle: scope).match == .exact("system"))
    #expect(session.keyDown(root, isRepeat: true, bundle: scope).disposition == .suppress)
  }

  @Test(arguments: ["script", "menu", "exactHold"])
  func `standalone menu passes through a reserved continuation and its repeats`(scenario: String) async throws {
    let globalScript = scenario == "script"
    let app = try injectedKeyboardTarget()
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":"Continue"},\#
    "tokens":[{"menuItem":{"name":"Debug"}},{"menuItem":{"name":"Continue"}}]}}
    """#
    let chord = #"{"key":"v","modifiers":["^"]}"#
    let sequence = #"{"key":"w","modifiers":["^"]},"# + chord
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    for timed in [true, false] {
      let other = globalScript ?
        #"""
        {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"fixture"}},"meta":{"id":"other",\#
        "name":"Script","enabled":true}}}
        """# :
        #"{"unknownCommand":{"meta":{"id":"other","enabled":true,"name":"Other"}}}"#
      let draft = try await imported(
        [
          row("menu", chord, command: menu, options: scenario == "exactHold" ? #""holdDuration":0.1,"# : ""),
          row(
            "sequence",
            sequence,
            command: other,
            options: timed ? #""holdDuration":0.05,"# : #""allowRepeat":false,"#,
          ),
        ],
        bundle: app.bundleIdentifier,
      )
      var file = try #require(draft.document.file)
      #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
      if globalScript { moveScriptToGlobalGroup(&file) }
      try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
      file.requiresActivationReview = false
      let route = file.approvedImportedKeyboardRoutes(layout: layout)["menu"]
      if timed {
        #expect(route == nil)
        continue
      }
      try await verifyReservedContinuation(
        app: app,
        file: file,
        route: route,
        scenario: scenario,
      )
    }
  }

  @Test func `playback guards one global incoming path across duplicate claims and modifier changes`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a"},{"key":"b"}]}}},\#
    "meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let chord = #"{"key":"j","modifiers":["@"]}"#
    let prefix = #"{"key":"m","modifiers":["fn"]},"#
    let draft = try await imported([
      row("play", chord, command: output, options: #""allowRepeat":false,"#),
      row("a", prefix + chord), row("b", prefix + chord),
      row("different", #"{"key":"k","modifiers":["fn"]},"# + chord),
    ], bundle: app.bundleIdentifier)
    try await verifyIncomingPlayback(app: app, draft: draft)
  }

  private func verifyIncomingPlayback(
    app: NSRunningApplication,
    draft: ConfigurationWriter.LegacyImport,
  ) async throws {
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    let paths = Array(file.configurations[0].groups[0].workflows.dropFirst())
    file.configurations[0].groups[0].workflows.removeLast(3)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: Array(paths.prefix(2)),
    ))
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["play"])
    #expect(route.guardedIncomingPaths?.map { $0.map(\.display) } == [["fn m", "@ j"]])
    let approved = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let (keyboard, context) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var delivered: [String] = []
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected dispatch") },
      runMatchedMenu: { id, _ in delivered.append(id) },
    )
    func press(_ key: ConfigurationFile.ImportedKeyboardRoute.Key) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      let consumed = context.deliver(type: .keyDown, event: event) == nil
      event.type = .keyUp
      _ = context.deliver(type: .keyUp, event: event)
      return consumed
    }
    for key in try #require(route.guardedIncomingPaths?.first) {
      #expect(try !press(key))
    }
    #expect(try press(route.keys[0]))
    let deadline = ContinuousClock.now + .seconds(1)
    while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(delivered == ["play"])
    file.configurations[0].groups[1].workflows.append(paths[2])
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["play"] == nil)
    #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["play"] == nil)
  }

  private func verifyReservedContinuation(
    app: NSRunningApplication,
    file: ConfigurationFile,
    route: ConfigurationFile.ImportedKeyboardRoute?,
    scenario: String,
  ) async throws {
    let path = try #require(route?.guardedIncomingPaths?.first)
    if scenario == "exactHold" { #expect(route?.menuHoldDuration == 0.1 && route?.dispatchesRepeat == true) }
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var delivered: [String] = []
    try keyboard.replace(
      from: ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected dispatch") },
      runMatchedMenu: { id, _ in delivered.append(id) },
    )
    for (index, key) in (path + [path[1]]).enumerated() {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect((tap.deliver(type: .keyDown, event: event) == nil) == (index == 2))
      if index == 1 {
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(tap.deliver(type: .keyDown, event: event) != nil)
      }
      event.type = .keyUp
      _ = tap.deliver(type: .keyUp, event: event)
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(delivered == ["menu"])
  }

  private func moveScriptToGlobalGroup(_ file: inout ConfigurationFile) {
    let reserved = file.configurations[0].groups[0].workflows.removeLast()
    file.configurations[0].groups.append(.init(
      id: "scripts",
      name: "Scripts",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [reserved],
    ))
  }
}
