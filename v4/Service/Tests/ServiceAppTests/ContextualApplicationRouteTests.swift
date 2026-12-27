import AppKit
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
struct ContextualApplicationRouteTests {
  @Test(arguments: [0, 1, 2])
  func `ID-only Open requires exactly one registration`(registrations: Int) async throws {
    let id = "org.example.IDOnlyOpenFixture"
    var host = ModeLaunchHost.installedFixture(id, path: "/Fixtures/IDOnlyOpen.app")
    let fixture = host.registrations(id)
    host.registrations = { _ in Array(repeating: fixture[0], count: registrations) }
    var calls = 0
    let runner = ServiceRunner(
      runApplication: { action, bundle, modifiers in
        #expect(action == .open && bundle == id && modifiers.isEmpty)
        calls += 1
        return true
      }, modeHost: host, openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    if registrations == 1 {
      #expect(try await runner.run(.openApp, argument: id, includeOutput: false).outcome == .succeeded)
    } else {
      await #expect(throws: ServiceIPC.Failure.commandFailed) {
        try await runner.run(.openApp, argument: id, includeOutput: false)
      }
    }
    #expect(calls == (registrations == 1 ? 1 : 0))
  }

  @Test(arguments: [false, true])
  func `original Switch Space retains the archived Keyboard Cowboy v3 destination`(drift: Bool) async throws {
    let bundle = "com.zenangst.Keyboard-Cowboy"
    let saved = "/Applications/Keyboard Cowboy.app"
    let fixture = try writeContextualRoutes(bundle: bundle, path: saved)
    defer { try? FileManager.default.removeItem(at: fixture) }
    let document = try await approveContextualRoutes(url: fixture)
    let app = RepeatTestApplication()
    var host = ModeLaunchHost.installedFixture(bundle, path: saved)
    let expected = host.registrations
    let moved = ModeLaunchHost.installedFixture(bundle, path: "/Fixtures/Second.app").registrations
    var passedPreflight = false
    var dispatching = false
    var launched: [String] = []
    host.registrations = { id in
      if !dispatching { passedPreflight = true }
      return dispatching && drift ? moved(id) : expected(id)
    }
    host.running = { _ in [] }
    let runner = ServiceRunner(
      frontmostApplication: {
        if passedPreflight { dispatching = true }
        return app
      }, runApplication: { _, _, _ in
        Issue.record("Original Switch Space discarded the saved URL")
        return false
      }, modeHost: host, openSavedApplication: { command in
        #expect(command.application.bundleIdentifier == bundle && command.modifiers == [.switchSpace])
        launched.append(command.application.path)
        return true
      },
      openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    if drift {
      await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run("open", origin: origin) }
    } else {
      #expect(try await runner.run("open", origin: origin) == .succeeded)
    }
    #expect(passedPreflight && dispatching)
    #expect(launched == (drift ? [] : [saved]))
  }

  @Test func `standalone open and scoped cycle yield to incoming pairs and triples`() async throws {
    let apps = NSWorkspace.shared
      .runningApplications
      .filter { isInjectedKeyboardTarget($0) }
    var app = try #require(apps.first)
    let scoped = try #require(apps.first { $0.bundleIdentifier != app.bundleIdentifier })
    let bundle = try #require(scoped.bundleIdentifier)
    let url = try writeContextualRoutes(bundle: bundle)
    defer { try? FileManager.default.removeItem(at: url) }
    let doc = try await approveContextualRoutes(url: url)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try verifyContextualRoutes(doc, layout: layout)
    let (keyboard, tap) = try contextualKeyboard(frontmost: { app })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var actions: [String] = []
    var completed = 0
    let runner = ServiceRunner(
      frontmostApplication: { app }, hasAccessibility: { true },
      modeHost: .installedFixture(bundle, path: "/Applications/App.app"),
      recordAction: { action in
        switch action {
        case let .savedApplicationOpen(command, _):
          #expect(command.application.bundleIdentifier == bundle && command.modifiers == [.switchSpace])
          actions.append("open")
        case .originalWindowFocus(.cycle(.moveFocusToNextWindowFront)): actions.append("cycle")
        default: Issue.record("Unexpected action")
        }
      }, openEditor: {},
    )
    runner.loadConfiguration(doc)
    defer { runner.stop() }
    keyboard.replace(
      from: doc,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, pid in
        do {
          #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
        } catch { Issue.record(error) }
        completed += 1
      },
    )
    for (index, target) in [app, scoped].enumerated() {
      app = target
      for key in ["p", "m", "Space", "m", "m"] { #expect(try !press(key, layout: layout, tap: tap)) }
      #expect(try press("m", layout: layout, tap: tap))
      let deadline = ContinuousClock.now + .seconds(1)
      while completed <= index, ContinuousClock.now < deadline { await Task.yield() }
    }
    #expect(actions == ["open", "cycle"])
  }

  private func verifyContextualRoutes(
    _ doc: ConfigurationDocument, layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) throws {
    var changed = try #require(doc.file)
    try #require(Set(changed.approvedImportedKeyboardRoutes(layout: layout).keys) == ["open", "cycle"])
    changed.configurations[0].groups[0].workflows[2].isEnabled = false
    #expect(changed.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  }

  private func press(
    _ label: String,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    tap: MachPortSystem.EventTap.Context,
  ) throws -> Bool {
    let code = try #require(KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
      .signature(for: .init(key: label, modifiers: [.function]))?
      .keyCode)
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    event.flags = .maskNonCoalesced
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    let consumed = tap.deliver(type: .keyDown, event: event) == nil
    event.type = .keyUp
    _ = tap.deliver(type: .keyUp, event: event)
    return consumed
  }

  private func writeContextualRoutes(bundle: String, path: String = "/Applications/App.app") throws -> URL {
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Apps","workflows":[
      {"id":"open","name":"Open","commands":[{"applicationCommand":{"action":"open",\#
    "application":{"bundleIdentifier":"\#(bundle)","bundleName":"App","displayName":"App",\#
    "path":"\#(path)"},"meta":{"id":"a","enabled":true,"name":"Open"}}}],\#
    "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"m","modifiers":["fn"]}]}}},
      {"id":"pair","name":"Pair","commands":[],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"p",\#
    "modifiers":["fn"]},{"key":"m","modifiers":["fn"]}]}}},
      {"id":"triple","name":"Triple","commands":[],"trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
    "shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"m","modifiers":["fn"]},{"key":"m","modifiers":["fn"]}]}}}
    ]},{"id":"s","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"workflows":[
      {"id":"local-pair","name":"Local pair","commands":[],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"p",\#
    "modifiers":["fn"]},{"key":"m","modifiers":["fn"]}]}}},
      {"id":"cycle","name":"Next","commands":[{"windowFocusCommand":{"kind":"moveFocusToNextWindowFront",\#
    "meta":{"id":"w","enabled":true,"name":"Next"}}}],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"m",\#
    "modifiers":["fn"]}]}}}
    ]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url)
    return url
  }

  private func approveContextualRoutes(
    url: URL,
  ) async throws -> ConfigurationDocument {
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    let command = try #require(file.configurations[0].groups[0].workflows[0].commands.first?.editableOpenAppCommand)
    try file.setOpenApp(
      at: .init(configurationID: "c", groupID: "g", workflowID: "open"),
      commandID: "a",
      application: command.application,
      modifiers: [.switchSpace],
    )
    await file.migrateLegacyKeyboardTriggers()
    return try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
      .document
  }

  private func contextualKeyboard(
    frontmost: @escaping @MainActor () -> NSRunningApplication?,
  ) throws -> (KeyboardActivation, MachPortSystem.EventTap.Context) {
    var context: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, ctx in context = ctx; return ctx }, stop: { _, _, _ in }),
      )
    }, frontmost: frontmost, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(
      remap: { event in event.event.flags.insert(.maskSecondaryFn); return true },
      onDisruption: { _ in },
    )
    return try (keyboard, #require(context))
  }
}

extension ContextualApplicationRouteTests {
  @Test(arguments: [false, true])
  func `retired App Focus cannot run and approved Open still switches Space`(tiled: Bool) async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let tilingField = tiled ? #","tiling":"arrangeQuarters""# : ""
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Apps","workflows":[
      {"id":"open","name":"Browser","commands":[{"applicationCommand":{"action":"open",\#
    "application":{"bundleIdentifier":"org.example.Browser","bundleName":"Browser","displayName":"Browser",\#
    "path":"/Applications/Browser.app"},"meta":{"id":"a","enabled":true,"name":"Open"}}}],\#
    "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"b","modifiers":["fn"]}]}}},
      {"id":"focus","name":"Terminal","commands":[{"bundledCommand":{"kind":{"appFocus":{"command":{"id":"f",\#
    "bundleIdentifer":"org.example.Terminal","createNewWindow":true,"hideOtherApps":true\#(tilingField)}}},\#
    "meta":{"id":"step","enabled":true,"name":"Focus"}}}],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"t",\#
    "modifiers":["fn","@"]}]}}}
    ]},{"id":"other","name":"Scoped","rule":{"allowedBundleIdentifiers":["org.example.Other"]},"workflows":[
      {"id":"scoped","name":"Reserved","commands":[],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"b",\#
    "modifiers":["fn"]}]}}}
    ]}]}]
    """#
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    try await verifyRetiredFocus(url: url, tiled: tiled)
  }

  private func verifyRetiredFocus(
    url: URL, tiled: Bool,
  ) async throws {
    defer { try? FileManager.default.removeItem(at: url) }
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    var file = try #require(draft.file)
    let app = try #require(file.configurations[0].groups[0].workflows[0].commands.first?.editableOpenAppCommand)
    try file.setOpenApp(
      at: .init(configurationID: "c", groupID: "g", workflowID: "open"),
      commandID: "a",
      application: app.application,
      modifiers: [.switchSpace],
    )
    await file.migrateLegacyKeyboardTriggers()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let workflow = file.configurations[0].groups[0].workflows[1]
    #expect(workflow.importedKeyboardRoute == nil)
    let focus = ConfigurationDocument.ArchivedAppFocus(
      bundleIdentifier: "org.example.Terminal", tiling: tiled ? "arrangeQuarters" : nil,
      createNewWindow: true, hideOtherApps: true, meta: .init(id: "step", name: "Focus"),
    )
    let key = try #require(KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
      .signature(for: .init(key: "t", modifiers: [.function, .leftCommand])))
    let keys = [ConfigurationFile.ImportedKeyboardRoute.Key(display: "fn @ t", code: key.keyCode, flags: key.flags)]
    file.configurations[0].groups[0].workflows[1].importedKeyboardRoute = .init(
      keys: keys,
      bundleIdentifier: nil,
      appFocus: focus,
    )
    #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["focus"] == nil)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    try await verifyDispatch(approved)

    var conflict = try #require(approved.file)
    conflict.configurations[0].groups[1].rule = nil
    let frontmost = try #require(NSWorkspace.shared.frontmostApplication)
    let runner = ServiceRunner(
      frontmostApplication: { frontmost },
      recordAction: { _ in Issue.record("Blocked route dispatched") },
      openEditor: {},
    )
    defer { runner.stop() }
    var disabled = try #require(approved.file)
    disabled.configurations[0].groups[0].workflows[0].isEnabled = false
    for (blocked, expected) in [(conflict, ServiceIPC.Failure.unsupportedWorkflow), (disabled, .workflowDisabled)] {
      #expect(blocked.approvedImportedKeyboardRoutes(layout: layout)["open"] == nil)
      try runner.loadConfiguration(ConfigurationReader.parse(blocked.encoded()))
      await #expect(throws: expected) {
        try await runner.run("open", origin: .keyboardTrigger(processIdentifier: frontmost.processIdentifier))
      }
    }
  }

  private func verifyDispatch(_ document: ConfigurationDocument) async throws {
    let file = try #require(document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let actions = routes.filter { $0.value.switchSpaceBundleIdentifier != nil }
    #expect(Set(actions.keys) == ["open"])
    #expect(routes["focus"] == nil)
    let session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    try await verifySpaceSwitch(actions: actions, session: session, document: document)
  }

  private func verifySpaceSwitch(
    actions: [String: ConfigurationFile.ImportedKeyboardRoute],
    session: KeyboardTriggers.OriginalKeyboardSession,
    document: ConfigurationDocument,
  ) async throws {
    var recorded: [ServiceRunner.Action] = []
    let runner = ServiceRunner(
      hasAccessibility: { true },
      canPost: { true },
      modeHost: .installedFixture("org.example.Browser", path: "/Applications/Browser.app"),
      recordAction: { recorded.append($0) },
      openEditor: { Issue.record("Unexpected editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    let pid = try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier)
    for origin in [WorkflowRuntime.Origin.manual, .keyboardTrigger(processIdentifier: pid)] {
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
        try await runner.run("focus", origin: origin)
      }
    }
    #expect(recorded.isEmpty)
    for (id, route) in actions {
      var matcher = session
      let key = try #require(route.keys.first?.signature)
      let withoutFn = key.flags & ~CGEventFlags.maskSecondaryFn.rawValue
      #expect(matcher.keyDown(
        .init(keyCode: key.keyCode, flags: withoutFn),
        isRepeat: false,
        bundle: "org.example.Unlisted",
      )
      .match == .noMatch)
      for excluded in route.excludedBundleIdentifiers ?? [] {
        #expect(matcher.keyDown(key, isRepeat: false, bundle: excluded).disposition == .passThrough)
      }
      if route.excludedBundleIdentifiers != nil {
        #expect(matcher.keyDown(key, isRepeat: false, bundle: nil).disposition == .passThrough)
      }
      #expect(matcher.keyDown(key, isRepeat: false, bundle: "org.example.Unlisted").match == .exact(id))
      #expect(matcher.keyDown(key, isRepeat: true, bundle: "org.example.Unlisted").match == .noMatch)
      recorded.removeAll()
      #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: -1)) == .noOp)
      #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
      #expect(recorded.count == 1)
      switch try #require(recorded.first) {
      case let .savedApplicationOpen(command, _):
        #expect(command.application.bundleIdentifier == route.switchSpaceBundleIdentifier)
        #expect(command.modifiers == [.switchSpace] && command.application.path == "/Applications/Browser.app")
      default: Issue.record("Unexpected contextual application dispatch")
      }
    }
  }
}
