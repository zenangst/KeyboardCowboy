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
    #"{"key":"o","modifiers":["r~"]}"#,
    #"{"key":"⎋","modifiers":["fn"]},{"key":"v","modifiers":["fn"]}"#,
  ])
  func `literal text shortcuts target the captured app and never submit`(keys: String) async throws {
    let text = #"""
    {"textCommand":{"kind":{"insertText":{"_0":{"input":"ø","mode":"Typing","actions":[],"meta":{"id":"t",\#
    "name":"Letter","enabled":true}}}}}}
    """#
    let submit = text.replacingOccurrences(of: #""actions":[]"#, with: #""actions":["insertEnter"]"#)
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let newline = text.replacingOccurrences(of: "ø", with: #"first\u2028second"#)
    let draft = try await imported(
      [
        row("letter", keys, command: text),
        row("submit", #"{"key":"f","modifiers":["@"]}"#, command: submit),
        row("newline", #"{"key":"j","modifiers":["@"]}"#, command: newline),
      ],
      bundle: #require(app.bundleIdentifier),
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var candidate = try #require(draft.document.file)
    try candidate.importOriginalKeyboardTriggers(in: "g", layout: layout)
    let document = try ConfigurationReader.parse(JSONEncoder().encode(candidate))
    try await verifyLiteralDispatch(app: app, layout: layout, document: document)
  }

  private func bindTextRoute(
    approved: ConfigurationDocument,
    runner: ServiceRunner,
    keyboard: KeyboardActivation,
  ) async throws {
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing application target") },
      runMatchedMenu: { id, target in
        do {
          _ = try await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
            matchedApplication: target,
          )
        } catch { Issue.record(error) }
      },
    )
  }

  @Test(arguments: ["held", "submit", "untimedOwner", "duplicate", "differentDelay"])
  func `timed keypad text follows a reserved Control leaf only while Space stays down`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try await textLeafFile(app: app, scenario: scenario)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    guard scenario == "held", layout.triggerKeyCode(for: "+", matchDisplayValue: true) == kVK_ANSI_KeypadPlus else {
      #expect(!file.hasImportedKeyboardRoutes)
      return
    }

    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
      .document
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["insert", "standalone", "owner"])
    let nested = try #require(routes["owner"])
    #expect(nested.sharedMenuLeaf == true && nested.dispatchesRepeat == true)
    #expect(routes["standalone"]?.guardedIncomingPaths?.count == 2)
    var unowned = try #require(approved.file)
    let index = try #require(unowned.configurations[0].groups[0].workflows.firstIndex { $0.id == "insert" })
    unowned.configurations[0].groups[0].workflows[index].importedKeyboardRoute = nil
    var rules: [KeyboardTriggers.Rule] = []
    let isolated = unowned.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    #expect(isolated.isEmpty)
    var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    #expect(session
      .receive(nested.keys[0].signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .noMatch)
    let route = try #require(routes["insert"])
    #expect(route.textDigest != nil && route.prefixHoldMilliseconds == 57 && route.dispatchesRepeat == nil)
    let trace = TextDispatch()
    let runner = textRunner(app: app, trace: trace)
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let (keyboard, context) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    bindTimedText(approved: approved, keyboard: keyboard, runner: runner, trace: trace)
    try await verifyTextKeys(context: context, route: route, nested: nested, trace: trace)
  }

  private func textLeafFile(
    app: NSRunningApplication,
    scenario: String,
  ) async throws -> ConfigurationFile {
    let root = #"{"key":"Space","modifiers":["^"]},"#
    let plus = #"{"key":"+"}"#
    let actions = scenario == "submit" ? #"["insertEnter"]"# : "[]"
    let text = #"""
    {"textCommand":{"kind":{"insertText":{"_0":{"input":"sample ","mode":"Instant","actions":\#(actions),\#
    "meta":{"id":"t","name":"","enabled":true}}}}}}
    """#
    let delay = #""holdDuration":0.05,"#
    let blocked = #"{"futureCommand":{}}"#
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let terminal = #"{"key":"u","modifiers":["^"]}"#
    let draft = try await imported([
      row("standalone", terminal, command: menu),
      row("incoming", #"{"key":"w","modifiers":["^"]},"# + terminal, command: blocked),
      row(
        "retained",
        root + terminal,
        command: blocked,
        options: delay + #""allowRepeat":false,"keepLastPartialMatch":true,"#,
      ),
      row("plain", root + #"{"key":"d"},{"key":"d"}"#, command: blocked),
      row("insert", root + plus, command: text, options: delay),
      row(
        "owner",
        root + (scenario == "duplicate" ? plus : #"{"key":","},{"key":"r"}"#),
        command: scenario == "held" ? menu : blocked,
        options: scenario == "untimedOwner" ? "" : scenario == "differentDelay" ? #""holdDuration":0.1,"# : delay,
      ),
    ], bundle: #require(app.bundleIdentifier))
    return try #require(draft.document.file)
  }

  private func verifyLiteralDispatch(
    app: NSRunningApplication,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    document: ConfigurationDocument,
  ) async throws {
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: document).document
    let file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["submit"] == nil)
    #expect(routes["newline"] == nil)
    let route = try #require(routes["letter"])
    #expect(route.textDigest != nil)
    var delivered: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        guard case let .text(insertion) = action else { Issue.record("Unexpected action"); return }

        delivered.append(insertion.input)
      },
      openEditor: {},
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("letter", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
    }
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }),
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    try await bindTextRoute(approved: approved, runner: runner, keyboard: keyboard)
    let context = try #require(tap)
    for key in route.keys {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = CGEventFlags(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(context.deliver(type: .keyDown, event: event) == nil)
      event.type = .keyUp
      _ = context.deliver(type: .keyUp, event: event)
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(delivered == ["ø"])
  }

  private final class TextDispatch {
    var delivered: [String] = []
    var menus = 0
    var nestedMenus = 0
    var insertionFinished = false
  }

  private func textRunner(
    app: NSRunningApplication,
    trace: TextDispatch,
  ) -> ServiceRunner {
    ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        guard case let .text(value) = action else { Issue.record("Unexpected action"); return }

        trace.delivered.append(value.input)
      },
      openEditor: {},
    )
  }

  private func bindTimedText(
    approved: ConfigurationDocument,
    keyboard: KeyboardActivation,
    runner: ServiceRunner,
    trace: TextDispatch,
  ) {
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected fallback") },
      runMatchedMenu: { id, target in
        if id == "standalone" { trace.menus += 1; return }
        if id == "owner" { trace.nestedMenus += 1; return }
        do {
          _ = try await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
            matchedApplication: target,
          )
          trace.insertionFinished = true
        } catch { Issue.record(error) }
      },
    )
  }

  private func verifyTextKeys(
    context: MachPortSystem.EventTap.Context,
    route: ConfigurationFile.ImportedKeyboardRoute,
    nested: ConfigurationFile.ImportedKeyboardRoute,
    trace: TextDispatch,
  ) async throws {
    func send(_ code: Int, _ type: CGEventType, flags: UInt64, repeated: Bool = false) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: type == .keyDown))
      event.type = type
      event.flags = CGEventFlags(rawValue: flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
      let result = context.deliver(type: type, event: event)
      if type != .flagsChanged { #expect(result == nil) }
    }
    let control = route.keys[0].flags, keypad = route.keys[1].flags
    try send(kVK_Space, .keyDown, flags: control)
    try await Task.sleep(for: .milliseconds(80))
    try send(kVK_ANSI_U, .keyDown, flags: control)
    try send(kVK_ANSI_U, .keyUp, flags: control)
    try send(kVK_Control, .flagsChanged, flags: CGEventFlags.maskNonCoalesced.rawValue)
    try send(kVK_ANSI_KeypadPlus, .keyDown, flags: keypad)
    try send(kVK_ANSI_KeypadPlus, .keyDown, flags: keypad, repeated: true)
    try send(kVK_ANSI_KeypadPlus, .keyUp, flags: keypad)
    try send(kVK_Space, .keyUp, flags: CGEventFlags.maskNonCoalesced.rawValue)
    let deadline = ContinuousClock.now + .seconds(1)
    while !trace.insertionFinished, ContinuousClock.now < deadline { await Task.yield() }
    #expect(trace.delivered == ["sample "])
    #expect(trace.menus == 0)
    try send(kVK_ANSI_U, .keyDown, flags: control)
    while trace.menus == 0, ContinuousClock.now < deadline { await Task.yield() }
    #expect(trace.menus == 1)
    try send(kVK_ANSI_U, .keyDown, flags: control, repeated: true)
    while trace.menus == 1, ContinuousClock.now < deadline { await Task.yield() }
    try send(kVK_ANSI_U, .keyUp, flags: control)
    #expect(trace.menus == 2)
    try send(kVK_Space, .keyDown, flags: control)
    try await Task.sleep(for: .milliseconds(80))
    try send(kVK_Control, .flagsChanged, flags: CGEventFlags.maskNonCoalesced.rawValue)
    let middle = nested.keys[1], last = nested.keys[2]
    try send(Int(middle.code), .keyDown, flags: middle.flags)
    try send(Int(middle.code), .keyUp, flags: middle.flags)
    for index in 0 ... 1 {
      try send(Int(last.code), .keyDown, flags: last.flags, repeated: index == 1)
      let end = ContinuousClock.now + .seconds(1)
      while trace.nestedMenus <= index, ContinuousClock.now < end { await Task.yield() }
    }
    try send(Int(last.code), .keyUp, flags: last.flags)
    try send(kVK_Space, .keyUp, flags: last.flags)
    #expect(trace.nestedMenus == 2)
  }
}
