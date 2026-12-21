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
  @Test func `global key pairs yield to scoped claims and reject competing global roots`() async throws {
    let key = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a"}]}}},\#
    "meta":{"id":"first","name":"Key","enabled":true}}}
    """#
    let trigger = #"{"key":"g","modifiers":["@"]}"#
    let pair = row(
      "pair",
      trigger,
      command: key + "," + key.replacingOccurrences(of: "first", with: "second"),
      options: #""allowRepeat":false,"#,
    )
    let draft = try await imported([pair, row("blocked", trigger, options: #""passthrough":true,"#)])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    var global = file.configurations[0].groups[0].workflows.removeFirst()
    global.execution = "serial"
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [global],
    ))
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = false
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["pair"])
    #expect(route.keyboardPairDigest != nil && route.dispatchesRepeat == nil)
    #expect(!route.matchesScope(scope) && route.matchesScope("org.example.Other"))
    file.configurations[0].groups[0].rule = nil
    #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["pair"] == nil)

    // A global replacement cannot take the scoped pair's key, even with its own deny list.
    file.configurations[0].groups[1].rule = .init(#"{"allowedBundleIdentifiers":["\#(scope)"]}"#)
    file.configurations[0].groups[0].rule = .init(#"{"disallowedBundleIdentifiers":["\#(scope)"]}"#)
    let replacement = try await imported([row("replacement", trigger, command: key)])
    let replacementFile = try #require(replacement.document.file)
    file.configurations[0].groups[0].workflows = replacementFile.configurations[0].groups[0].workflows
    let routes = file.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    #expect(routes["pair"]?.matchesScope(scope) == true)
    #expect(routes["replacement"]?.matchesScope(scope) == false)
    #expect(routes["replacement"]?.matchesScope("org.example.Other") == true)
  }

  @Test(arguments: [1, 2, 3], [false, true])
  func `reviewed pairs repeat only the held terminal and reserve unavailable siblings`(
    length: Int,
    remappedControl: Bool,
  ) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let approved = try await approveHeldPair(app: app, layout: layout, length: length)
    var rules: [KeyboardTriggers.Rule] = []
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let route = try #require(routes["pair"])
    #expect(routes["submit"] == nil)
    #expect(route.dispatchesRepeat == true)
    #expect((route.claimsSharedPrefix == true) == (length > 1))
    let (keyboard, context) = try heldPairKeyboard(app: app, remappedControl: remappedControl)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    let trace = PairTrace()
    let runner = bindHeldPair(app: app, keyboard: keyboard, approved: approved, trace: trace)
    defer { runner.stop() }
    try await verifyHeldPair(
      context: context, routes: routes, rules: rules, remappedControl: remappedControl, trace: trace,
    )
  }

  private func approveHeldPair(
    app: NSRunningApplication,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    length: Int,
  ) async throws -> ConfigurationDocument {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"start","name":"Menu","enabled":true,"delay":10},\#
    "tokens":[{"menuItem":{"name":"Edit"}},{"menuItem":{"name":"Select All"}}]}}
    """#
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"l","modifiers":["@"]},\#
    {"key":"→"}]}}},"meta":{"id":"end","name":"Keys","enabled":true}}}
    """#
    let keys = ["g", "a", "b"].prefix(length).map { #"{"key":"\#($0)","modifiers":["^"]}"# }
    func pair(_ id: String, _ path: [String], _ command: String) -> String {
      row(id, path.joined(separator: ","), command: menu + "," + command)
        .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"serial""#)
    }
    let terminal = #"{"key":"d","modifiers":["^"]}"#
    let blocked = Array(keys.dropLast()) + [terminal]
    var rows = [pair("pair", keys, output), pair("submit", blocked, output.replacingOccurrences(of: "→", with: "↩"))]
    if length > 1 { rows.append(pair("standalone", [terminal], output)) }
    let draft = try await imported(rows, bundle: app.bundleIdentifier)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    return try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  }

  private func heldPairKeyboard(
    app: NSRunningApplication,
    remappedControl: Bool,
  ) throws -> (KeyboardActivation, MachPortSystem.EventTap.Context) {
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }),
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { event in
      if remappedControl, let flags = ModifierRemapInput.control.replacingPressedState(
        in: event.event.flags,
        with: true,
      ) {
        event.event.flags = flags
      }
      return true
    }, onDisruption: { _ in })
    return try (keyboard, #require(tap))
  }

  private final class PairTrace {
    var actions: [String] = []
    var completed = 0
  }

  private func bindHeldPair(
    app: NSRunningApplication,
    keyboard: KeyboardActivation,
    approved: ConfigurationDocument,
    trace: PairTrace,
  ) -> ServiceRunner {
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      pickOriginalMenuBar: { menu, _ in
        #expect(menu.meta.delay == 10)
        trace.actions.append("menu")
        return true
      },
      postKeyboardSequence: { sequence, _, _ in
        trace.actions += sequence.layoutPlayback?.keys.map(\.label) ?? []
        return true
      },
      openEditor: {},
    )
    runner.loadConfiguration(approved)
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing captured target") },
      runMatchedMenu: { id, target in
        defer { trace.completed += 1 }
        do { _ = try await runner.run(
          id,
          origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
          matchedApplication: target,
        ) } catch { Issue.record(error) }
      },
    )
    return runner
  }

  private func verifyHeldPair(
    context: MachPortSystem.EventTap.Context,
    routes: [String: ConfigurationFile.ImportedKeyboardRoute],
    rules: [KeyboardTriggers.Rule],
    remappedControl: Bool,
    trace: PairTrace,
  ) async throws {
    let route = try #require(routes["pair"])
    let length = route.keys.count
    func send(_ code: UInt16, _ flags: UInt64, up: Bool = false, repeating: Bool = false) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: !up))
      event.flags = CGEventFlags(rawValue: flags)
      if remappedControl {
        event.flags = try #require(ModifierRemapInput.control.replacingPressedState(in: event.flags, with: false))
      }
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      #expect(context.deliver(type: event.type, event: event) == nil, "code \(code), up \(up)")
    }
    func prefix() throws {
      for key in route.keys.dropLast() {
        try send(key.code, key.flags)
        try send(key.code, key.flags, up: true)
      }
    }
    if length > 1 {
      let standalone = try #require(routes["standalone"])
      #expect(standalone.guardedIncomingPaths?.first?.count == length)
      try prefix()
      let unavailable = try #require(rules.first { $0.workflowID == "submit" && !$0.isAvailable }?.continuation.last)
      try send(unavailable.keyCode, unavailable.flags)
      try send(unavailable.keyCode, unavailable.flags, up: true)
    }
    try prefix()
    let leaf = try #require(route.keys.last)
    for press in 1 ... 2 {
      try send(leaf.code, leaf.flags, repeating: press == 2)
      if press == 1 { try send(leaf.code, leaf.flags, repeating: true) }
      let deadline = ContinuousClock.now + .seconds(1)
      while trace.completed < press, ContinuousClock.now < deadline { await Task.yield() }
      try #require(trace.actions == Array(repeating: ["menu", "l", "→"], count: press).flatMap(\.self))
    }
    try send(leaf.code, leaf.flags, repeating: true)
    try send(leaf.code, leaf.flags, up: true)
    await Task.yield()
    #expect(trace.completed == 2 && trace.actions.count == 6)
    if let standalone = routes["standalone"]?.keys.first {
      try send(standalone.code, standalone.flags)
      try send(standalone.code, standalone.flags, up: true)
      let deadline = ContinuousClock.now + .seconds(1)
      while trace.completed < 3, ContinuousClock.now < deadline { await Task.yield() }
      #expect(trace.completed == 3 && trace.actions.count == 9)
    }
  }
}
