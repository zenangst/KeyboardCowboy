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
  @Test(arguments: Array(0 ... 20))
  func `serial search tries every menu and requires verified selection before posting`(scenario: Int) async throws {
    let app = try injectedKeyboardTarget()
    let search = searchMenuCommand(scenario: scenario)
    let draft = try await imported(
      [search, row("one", space + #",{"key":"g"}"#), row("two", space + #",{"key":"k"}"#)],
      bundle: app.bundleIdentifier,
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try searchMenuFile(draft: draft)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if [12, 13].contains(scenario) {
      #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
      return
    }
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
      .document
    let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["search"])
    #expect(route.serialSelectionSearch == true && route.prefixHoldMilliseconds == 57 && route.dispatchesRepeat == nil)
    let calls = try await dispatchSerialSearch(app: app, scenario: scenario, approved: approved)
    let expected = [8: [], 9: ["m0", "m1"], 11: ["m0"], 14: ["m0"], 15: [], 17: [], 18: []][scenario] ?? [
      "m0",
      "m1",
      "m2",
    ]
    let trace = expected + ((1 ... 7).contains(scenario) ? ["key"] : [])
    #expect(calls == trace)
  }

  private func searchMenuCommand(
    scenario: Int,
  ) -> String {
    let menus = (0 ..< 3).map { i in
      #"""
      {"menuBarCommand":{"meta":{"id":"m\#(i)","name":"","enabled":true},"tokens":[{"menuItem":{"name":"Find"}},\#
      {"menuItem":{"name":"Path \#(i)"}}]}}
      """#
    }
    let key = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,\#
    "keyboardShortcuts":[{"key":"\#(scenario == 13 ? "↩" : "d")","modifiers":["$","@"]}]}}},"meta":{"id":"key",\#
    "name":"","enabled":true}}}
    """#
    return row(
      "search",
      space + #",{"key":"w"}"#,
      command: (menus + [key]).joined(separator: ","),
      options: #""holdDuration":0.05,"allowRepeat":\#(scenario == 12),"#,
    )
    .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"serial""#)
  }

  private func searchMenuFile(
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

  @Test(arguments: ["uniform", "mixed", "duplicate", "retained"])
  func `timed function menu changes modifiers only after the scoped family hold`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let (_, draft) = try await timedMenuDraft(bundle: bundle, scenario: scenario)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try timedMenuFile(draft: draft)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    guard scenario == "uniform" else {
      #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
      return
    }

    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
      .document
    var rules: [KeyboardTriggers.Rule] = []
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let route = try #require(routes["menu"])
    #expect(route.dispatchesRepeat == true && route.prefixHoldMilliseconds == 57 && route.claimsSharedPrefix == true)
    let path = try nestedMenuPath(bundle: bundle, rules: rules, routes: routes)
    try await verifyTimedMenu(app: app, approved: approved, route: route, path: path)
  }

  private func timedMenuDraft(
    bundle: String,
    scenario: String,
  ) async throws -> (String, ConfigurationWriter.LegacyImport) {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let delay = #""holdDuration":0.05,"#
    let shifted = #",{"key":"p","modifiers":["r$"]}"#
    let blocked = #"{"futureCommand":{}}"#
    let draft = try await imported([
      row("menu", space + shifted, command: menu, options: delay),
      row("reserved", space + (scenario == "duplicate" ? shifted : #",{"key":"w"}"#), command: blocked, options: delay),
      row("other", space + #",{"key":"e"}"#, command: blocked, options: delay),
      row(
        "modified",
        space + #",{"key":"/","modifiers":["fn"]},{"key":"w","modifiers":["fn"]}"#,
        command: blocked,
        options: delay,
      ),
      row(
        "nested",
        space + #",{"key":"/"},{"key":"g"}"#,
        command: menu,
        options: scenario == "mixed" ? "" : delay +
          (scenario == "retained" ? #""keepLastPartialMatch":true,"# : #""allowRepeat":false,"#),
      ),
      row("one", space + #",{"key":"g"}"#), row("two", space + #",{"key":"k"}"#),
    ], bundle: bundle)
    return (menu, draft)
  }

  private func timedMenuFile(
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

  private func nestedMenuPath(
    bundle: String,
    rules: [KeyboardTriggers.Rule],
    routes: [String: ConfigurationFile.ImportedKeyboardRoute],
  ) throws -> [KeyboardTriggers.Signature] {
    let scoped = rules
      .filter { $0.allowedBundleIdentifiers.contains(bundle) && $0.workflowID != "one" && $0.workflowID != "two" }
    #expect(scoped.count == 5)
    let nested = try #require(routes["nested"])
    #expect(nested.sharedMenuLeaf == true && nested.prefixHoldMilliseconds == 57 && nested.dispatchesRepeat == nil)
    let path = nested.keys.map(\.signature)
    let matcher = KeyboardTriggers.Matcher(rules: rules)
    var unowned = KeyboardTriggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
    #expect(unowned.receiveDecision(path[0], at: .zero, frontmostBundleIdentifier: bundle) { $0 == "nested" }
      .match == .noMatch)
    for interval in [1, 49, 57] {
      var session = KeyboardTriggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
      #expect(session.receive(path[0], at: .zero, frontmostBundleIdentifier: bundle) == .partial)
      let middle = session.receiveDecision(path[1], at: .milliseconds(57), frontmostBundleIdentifier: bundle)
      #expect(middle.match == .partial && middle.replayTaps.isEmpty && session.heldPrefixSignature == path[0])
      #expect(session.releaseDecision(keyCode: path[1].keyCode, at: .milliseconds(58)).replayTaps.isEmpty)
      var cancelled = session
      _ = cancelled.release(keyCode: path[0].keyCode)
      #expect(cancelled.receive(path[2], at: .milliseconds(59), frontmostBundleIdentifier: bundle) == .noMatch)
      let leaf = session.receiveDecision(path[2], at: .milliseconds(57 + interval), frontmostBundleIdentifier: bundle)
      #expect(leaf.match == .exact("nested") && leaf.replayTaps.isEmpty)
    }
    for rule in scoped where rule.workflowID != "menu" && rule.workflowID != "nested" {
      #expect(!rule.isAvailable)
      var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
      #expect(session.receive(rule.signature, at: .zero, frontmostBundleIdentifier: bundle) == .partial)
      for (index, key) in rule.continuation.enumerated() {
        let match = session.receive(key, at: .milliseconds(57 * (index + 1)), frontmostBundleIdentifier: bundle)
        #expect(match == (index + 1 == rule.continuation.count ? .unavailable : .partial))
      }
    }
    return path
  }

  private func dispatchSerialSearch(
    app: NSRunningApplication,
    scenario: Int,
    approved: ConfigurationDocument,
  ) async throws -> [String] {
    var calls: [String] = []
    var picked = false
    var access = true, posting = true
    let runner = ServiceRunner(
      frontmostApplication: { scenario == 11 && !calls.isEmpty ? nil : app },
      hasAccessibility: { access },
      canPost: { posting },
      pickOriginalMenuBar: { menu, _ in
        let index = calls.count
        calls.append(menu.meta.id)
        if scenario == 9, index == 1 { throw CancellationError() }
        let hit = scenario >= 8 || scenario & (1 << index) != 0
        picked = picked || hit
        return hit
      }, captureSelectionSearch: { _ in
        if scenario == 8 { return nil }
        if scenario == 17 { access = false }
        if scenario == 18 { posting = false }
        return { success in
          #expect(access && posting)
          if calls.count == 3 {
            if scenario == 19 { access = false }
            if scenario == 20 { posting = false }
          }
          #expect(success == picked)
          return !(scenario == 10 && calls.count == 3 || scenario == 14 && calls.count == 1)
        }
      }, secureInput: { scenario == 15 || scenario == 16 && calls.count == 3 },
      postKeyboardSequence: { sequence, _, target in
        #expect(target == app)
        calls.append(sequence.meta.id)
        return true
      },
      openEditor: {},
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    do {
      _ = try await runner.run(
        "search",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app,
      )
    } catch { #expect(scenario >= 8, "\(error), calls: \(calls)") }
    return calls
  }

  private func verifyTimedMenu(
    app: NSRunningApplication,
    approved: ConfigurationDocument,
    route: ConfigurationFile.ImportedKeyboardRoute,
    path: [KeyboardTriggers.Signature],
  ) async throws {
    var picks: [String] = []
    let (keyboard, context) = try timedMenuKeyboard(app: app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected fallback") },
      runMatchedMenu: { id, target in
        #expect(target == app)
        picks.append(id)
      },
    )
    func send(_ key: UInt16, _ type: CGEventType, repeatDown: Bool = false, flags: CGEventFlags? = nil) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type == .keyDown))
      event.type = type
      event.flags = flags ?? (key == kVK_Space ? .maskNonCoalesced : .init(rawValue: route.keys[1].flags))
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatDown ? 1 : 0)
      let result = context.deliver(type: type, event: event)
      if type != .flagsChanged { #expect(result == nil) }
    }
    try send(route.keys[0].code, .keyDown)
    try await Task.sleep(for: .milliseconds(80))
    try send(UInt16(kVK_RightShift), .flagsChanged)
    for index in 0 ... 1 {
      try send(route.keys[1].code, .keyDown, repeatDown: index == 1)
      let deadline = ContinuousClock.now + .seconds(1)
      while picks.count <= index, ContinuousClock.now < deadline { await Task.yield() }
    }
    try send(route.keys[1].code, .keyDown, repeatDown: true, flags: [.maskShift, .maskNonCoalesced])
    await Task.yield()
    try send(route.keys[1].code, .keyUp)
    try send(route.keys[0].code, .keyUp)
    #expect(picks == ["menu", "menu"])
    try send(path[0].keyCode, .keyDown)
    try await Task.sleep(for: .milliseconds(80))
    for key in path.dropFirst() {
      try send(key.keyCode, .keyDown, flags: .init(rawValue: key.flags))
      if key == path.last { try send(key.keyCode, .keyDown, repeatDown: true, flags: .init(rawValue: key.flags)) }
      try send(key.keyCode, .keyUp, flags: .init(rawValue: key.flags))
    }
    try send(path[0].keyCode, .keyUp)
    let deadline = ContinuousClock.now + .seconds(1)
    while picks.count < 3, ContinuousClock.now < deadline { await Task.yield() }
    #expect(picks == ["menu", "menu", "nested"])
  }

  private func timedMenuKeyboard(
    app: NSRunningApplication,
  ) throws -> (KeyboardActivation, MachPortSystem.EventTap.Context) {
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(
      makeRemapTap: { signature, handler, disrupted in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disrupted,
          operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }),
        )
      },
      frontmost: { app },
      canPost: { true },
      hasAccess: { true },
      secureInput: { false },
      postReplay: { _, _ in Issue.record("Unexpected tap replay") },
    )
    try keyboard.startRemapping(remap: { event in
      if event.keyCode == kVK_Space { event.event.flags.insert(.maskSecondaryFn) }
      return true
    }, onDisruption: { _ in })
    return try (keyboard, #require(tap))
  }
}
