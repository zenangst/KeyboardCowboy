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
  private struct GlobalPrefixContext {
    let file: ConfigurationFile
    let layout: KeyCodeSystem.Layout.LegacyShortcutLookup
    let app: NSRunningApplication
    let runner: ServiceRunner
    let approved: ConfigurationDocument
    let undated: Bool
    let effects: () -> [String]
  }

  @Test(arguments: [false, true])
  func `global function leaves cannot arm an unowned prefix`(undated: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = try await globalFunctionLeaves(directory: directory)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let app = try undated ? UndatedApp() : injectedKeyboardTarget()
    var effects: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        switch action {
        case .keyboardSequence: effects.append("leaf")
        case .notification(.dismissNotification): effects.append("dismiss")
        case .notification(.openNotification): effects.append("open")
        case .notification(.openNotificationDetails): effects.append("details")
        case .originalSystem(.fillAllOpenWindows): effects.append("fill")
        case .originalSystem(.minimizeAllOpenWindows): effects.append("minimize")
        case let .tidy(command):
          #expect(command.rules.map(\.tiling) == [.left, .right])
          effects.append("tidy")
        default: Issue.record("Unexpected action")
        }
      },
      openEditor: {},
    )
    defer { runner.stop() }
    let approved = try ConfigurationReader.parse(JSONEncoder().encode(file))
    runner.loadConfiguration(approved)
    if !undated {
      try await exerciseGlobalPrefixKeyboard(approved: approved, app: app)
    }
    try await verifyGlobalPrefixActions(.init(
      file: file,
      layout: layout,
      app: app,
      runner: runner,
      approved: approved,
      undated: undated,
      effects: { effects },
    ))
  }

  private func exerciseGlobalPrefixKeyboard(
    approved: ConfigurationDocument,
    app: NSRunningApplication,
  ) async throws {
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }),
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var modifier = SystemFunctionInput()
    modifier.rule = .init()
    try keyboard.startRemapping(remap: { event in
      do {
        return try modifier.route(event, eligible: true, emit: { _, _, _, _ in }) ?? true
      } catch { Issue.record(error); return false }
    }, forwardsContinuation: { modifier.forwardingContinuation }, finishMatch: { event, forwards in
      do {
        return try modifier.finishMatch(event, forwards: forwards, emit: { _, _, _, _ in })
      } catch { Issue.record(error); return false }
    }, onDisruption: { _ in })
    var dispatched: [String] = []
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unpinned dispatch") },
      runMatchedMenu: { id, _ in dispatched.append(id) },
    )
    let sink = try #require(tap)
    for (key, id) in [(kVK_Return, "open"), (kVK_ANSI_P, "details"), (kVK_ANSI_D, "dismiss")] {
      dispatched.removeAll()
      try sendGlobalPrefixEvent(sink, code: kVK_Tab, down: true)
      for code in [kVK_Space, kVK_ANSI_N, key] {
        try sendGlobalPrefixEvent(sink, code: code, down: true)
        try sendGlobalPrefixEvent(sink, code: code, down: false)
      }
      try sendGlobalPrefixEvent(sink, code: kVK_Tab, down: false)
      let deadline = ContinuousClock.now + .seconds(1)
      while dispatched.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
      #expect(dispatched == [id])
    }
    try verifyKeypadEnter(sink)
  }

  private func verifyKeypadEnter(_ sink: MachPortSystem.EventTap.Context) throws {
    try sendGlobalPrefixEvent(sink, code: kVK_Tab, down: true)
    for down in [true, false] {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(kVK_Return), keyDown: down))
      event.flags = .maskNonCoalesced
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      let forwarded = try #require(sink.deliver(type: event.type, event: event))
      #expect(forwarded.getIntegerValueField(.keyboardEventKeycode) == kVK_ANSI_KeypadEnter)
      #expect(forwarded.flags.contains([.maskSecondaryFn, .maskNumericPad]))
    }
    try sendGlobalPrefixEvent(sink, code: kVK_Tab, down: false)
  }

  private func sendGlobalPrefixEvent(
    _ sink: MachPortSystem.EventTap.Context,
    code: Int,
    down: Bool,
  ) throws {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: down))
    event.flags = .maskNonCoalesced
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    let output = sink.deliver(type: event.type, event: event)
    if code == kVK_Tab, !down {
      let code = output?.getIntegerValueField(.keyboardEventKeycode)
      #expect(output?.type == .flagsChanged && code == Int64(kVK_Function))
    } else {
      #expect(output == nil, "physical \(code), down \(down)")
    }
  }

  private func verifyGlobalPrefixActions(_ context: GlobalPrefixContext) async throws {
    let file = context.file
    let layout = context.layout
    let app = context.app
    let runner = context.runner
    let approved = context.approved
    let undated = context.undated
    let expected = undated ? ["fill", "minimize"] : ["leaf", "dismiss", "open", "details", "fill", "minimize"]
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("fill", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
    }
    if undated {
      #expect(try await runner.run(
        "minimize",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: UndatedApp(),
      ) == .noOp)
    }
    for id in expected {
      _ = try await runner.run(
        id,
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app,
      )
    }
    #expect(context.effects() == expected)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run(
        "tidy",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app,
      )
    }
    try await verifyTidyDispatch(context)
    if undated { return }
    try await verifyGlobalPrefixPlayback(file: file, layout: layout, app: app, approved: approved)
  }

  private func verifyTidyDispatch(_ context: GlobalPrefixContext) async throws {
    let app = context.app
    let runner = context.runner
    let tidyKeys = try #require(context.file.approvedImportedKeyboardRoutes(layout: context.layout)["tidy"]?.keys)
    for window: CGWindowID in [0, 42] {
      let (input, sink) = try playbackKeyboard(app, buttonWindow: { _ in window })
      defer { input.stop(); input.stopRemapping() }
      input.replace(
        from: context.approved,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unpinned action") },
        runWindow: { id, target, captured in
          #expect(captured == 42 && target == app && id == "tidy")
          do {
            _ = try await runner.run(
              id,
              origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
              matchedApplication: target,
              matchedWindowID: captured,
            )
          } catch { Issue.record(error) }
        },
      )
      for key in tidyKeys {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect(sink.deliver(type: .keyDown, event: event) == nil)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(sink.deliver(type: .keyDown, event: event) == nil)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        event.type = .keyUp
        #expect(sink.deliver(type: .keyUp, event: event) == nil)
      }
      let deadline = ContinuousClock.now + .seconds(1)
      while window != 0, !context.effects().contains("tidy"), ContinuousClock.now < deadline { await Task.yield() }
      #expect(context.effects().filter { $0 == "tidy" }.count == (window == 0 ? 0 : 1))
    }
  }

  private func verifyGlobalPrefixPlayback(
    file: ConfigurationFile,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    app: NSRunningApplication,
    approved: ConfigurationDocument,
  ) async throws {
    var file = file
    var stale = file
    try stale.setWindowTidy(
      at: .init(configurationID: "c", groupID: "g", workflowID: "tidy"),
      commandID: "tidy",
      rules: [.init(bundleIdentifier: "org.example.One", tiling: .right)],
    )
    stale.requiresActivationReview = false
    #expect(stale.approvedImportedKeyboardRoutes(layout: layout)["tidy"] == nil)
    var posted: [CGEvent] = []
    let (keyboard, tap) = try playbackKeyboard(app) { posted.append($0) }
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected queued playback") },
    )
    let keys = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["edges"]?.keys)
    for (index, key) in keys.enumerated() {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      if index == keys.count - 1 {
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(tap.deliver(type: .keyDown, event: event) == nil)
      }
      event.type = .keyUp
      #expect(tap.deliver(type: .keyUp, event: event) == nil)
    }
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyUp])
    let index = try #require(file.configurations[0].groups[0].workflows.firstIndex { $0.id == "edges" })
    try file.setCommandEnabled(
      true,
      commandID: "disabled",
      at: .init(configurationID: "c", groupID: "g", workflowID: "edges"),
    )
    file.requiresActivationReview = false
    #expect(file.configurations[0].groups[0].workflows[index].commands.count == 2)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["edges"] == nil)
    #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["earlier"] == nil)
  }

  @Test func `scoped playback overrides a shared global leaf without releasing unavailable siblings`() async throws {
    let root = #"{"key":"m","modifiers":["fn"]}"#
    let chord = root + #",{"key":"j","modifiers":["fn"]}"#
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[\#(chord)]}}},\#
    "meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let text = #"""
    {"textCommand":{"kind":{"insertText":{"_0":{"input":"ø","mode":"Typing","actions":[],"meta":{"id":"t",\#
    "name":"Letter","enabled":true}}}}}}
    """#
    let draft = try await imported([
      row(
        "scoped",
        chord,
        command: output.replacingOccurrences(of: #""j""#, with: #""a""#),
        options: #""allowRepeat":false,"#,
      ),
      row("blocked", root + #",{"key":"x","modifiers":["fn"]}"#, command: #"{"futureCommand":{}}"#),
      row("leaf", chord, command: output),
      row("notIdentity", root + #",{"key":"v","modifiers":["fn"]}"#, command: output),
      row("owner", root + #",{"key":"z"}"#, command: text, options: #""allowRepeat":false,"#),
    ])
    try verifyScopedMenuOwnership(draft)
  }

  private func verifyScopedMenuOwnership(_ draft: ConfigurationWriter.LegacyImport) throws {
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    let globals = Array(file.configurations[0].groups[0].workflows.suffix(3))
    file.configurations[0].groups[0].workflows.removeLast(3)
    file.configurations[0].groups[0].rule = .init(#"{"allowedBundleIdentifiers":["\#(scope)","org.example.Second"]}"#)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals,
    ))
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let leaf = try #require(routes["leaf"])
    #expect(routes["notIdentity"] == nil)
    #expect(leaf.usesPlaybackEdges && !leaf.matchesScope(scope))
    let local = try #require(routes["scoped"])
    #expect(local.guardedSharedPlayback == true && !local.usesPlaybackEdges)
    var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    let first = leaf.keys[0].signature, last = leaf.keys[1].signature
    let other = "org.example.Other"
    #expect(session
      .receiveDecision(first, at: .zero, frontmostBundleIdentifier: other, canRunWorkflow: { $0 == "leaf" })
      .disposition == .passThrough)
    for app in [other, scope, "org.example.Second"] {
      #expect(session.receive(first, at: .zero, frontmostBundleIdentifier: app) == .partial)
      #expect(session
        .receive(last, at: .zero, frontmostBundleIdentifier: app) == .exact(app == other ? "leaf" : "scoped"))
    }
    let blocked = try #require(rules.first { $0.workflowID == "blocked" }?.continuation.first)
    #expect(session.receive(first, at: .zero, frontmostBundleIdentifier: scope) == .partial)
    #expect(session.receive(blocked, at: .zero, frontmostBundleIdentifier: scope) == .unavailable)

    try verifyScopedGlobalPlayback(file: &file, layout: layout, app: injectedKeyboardTarget(), leaf: leaf)
  }

  private func verifyScopedGlobalPlayback(
    file: inout ConfigurationFile,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    app: NSRunningApplication,
    leaf: ConfigurationFile.ImportedKeyboardRoute,
  ) throws {
    var posted: [CGEvent] = []
    let first = leaf.keys[0].signature, last = leaf.keys[1].signature
    let (keyboard, context) = try playbackKeyboard(app) { posted.append($0) }
    defer { keyboard.stop(); keyboard.stopRemapping() }
    let approved = try ConfigurationReader.parse(JSONEncoder().encode(file))
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected queued playback") },
      runMatchedMenu: { _, _ in Issue.record("Unexpected queued playback") },
    )
    for (key, type, repeating) in [
      (first, CGEventType.keyDown, false),
      (first, .keyUp, false),
      (last, .keyDown, false),
      (last, .keyDown, true),
      (last, .keyUp, false),
    ] {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.keyCode, keyDown: type == .keyDown))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      #expect(context.deliver(type: type, event: event) == nil)
    }
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyDown, .keyDown, .keyUp, .keyUp])
    #expect(posted.map { $0.getIntegerValueField(.keyboardEventKeycode) } == (leaf.keys + leaf.keys + leaf.keys)
      .map { Int64($0.code) })
    #expect(posted.allSatisfy { $0.getIntegerValueField(.keyboardEventAutorepeat) == 0 })
    file.configurations[0].groups[1].workflows.removeLast()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["leaf"] == nil)
  }
}
