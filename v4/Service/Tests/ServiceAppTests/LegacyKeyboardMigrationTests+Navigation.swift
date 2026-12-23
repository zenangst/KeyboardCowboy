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
  @Test(arguments: ["record", "remove"])
  func `navigation macro needs exact side and reviewed window`(_ action: String) async throws {
    let app = try injectedKeyboardTarget()
    let command = #"""
    {"builtInCommand":{"kind":{"macro":{"action":{"id":"slot","kind":{"\#(action)":{}}}}},"meta":{"id":"step",\#
    "name":"Macro","enabled":true}}}
    """#
    let stroke = #"{"key":"j","modifiers":["r~","r@"]}"#
    let draft = try await imported([
      row("macro", stroke, command: command)
        .replacingOccurrences(of: #""id":"macro""#, with: #""id":"macro","execution":"concurrent""#),
    ])
    var file = try #require(draft.document.file)
    let freshCommand = try #require(file.configurations[0].groups[0].workflows[0].commands.first)
    #expect(freshCommand.legacyPayload == nil)
    guard case let .keyboardPanel(panelAction, macroID, metadata) = freshCommand.content else {
      Issue.record("Expected a native keyboard panel command")
      return
    }

    #expect(panelAction == (action == "remove" ? .removeMacro : .recordMacro))
    #expect(macroID == "slot")
    file.configurations[0].groups[0].rule = nil
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    #expect(file.requiresActivationReview && file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    file.requiresActivationReview = false
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["macro"])
    #expect(route.navigationMacro?.remove == (action == "remove"))
    let approved = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let state = NavigationState()
    let runner = navigationRunner(app: app, action: action, state: state)
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("macro") }
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("macro", origin: origin, matchedApplication: app)
    }
    let (keyboard, context) = try navigationKeyboard(app: app, state: state)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    bindNavigationWindow(approved: approved, runner: runner, origin: origin, keyboard: keyboard)
    try await verifyNavigationKeys(context: context, route: route, runner: runner, state: state)
    file.configurations[0].groups[0].workflows[0].commands[0] = .init(
      id: freshCommand.id, name: freshCommand.name, isEnabled: true, kind: freshCommand.kind,
      content: .keyboardPanel(panelAction, macroID: "other", metadata: metadata),
    )
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["macro"] == nil)
  }

  @Test func `unsupported built-ins do not acquire a trigger or expose a shadowed repeat action`() async throws {
    func builtin(_ id: String, _ key: String, _ kind: String, passthrough: Bool = false) -> String {
      row(
        id,
        #"{"key":"\#(key)"}"#,
        command: #"{"builtInCommand":{"kind":{\#(kind)},"meta":{"id":"step","name":"Action","enabled":true}}}"#,
        options: passthrough ? #""passthrough":true,"# : "",
      )
    }
    let repeatKind = #""repeatLastWorkflow":{}"#
    let draft = try await imported([
      builtin("repeat", "g", repeatKind),
      builtin("shadowed", "q", repeatKind),
      builtin("record", "q", #""macro":{"action":{"id":"a","kind":{"record":{}}}}"#),
      builtin("remove", "r", #""macro":{"action":{"id":"b","kind":{"remove":{}}}}"#),
      builtin("switcher", "w", #""windowSwitcher":{}"#),
      builtin(
        "missing",
        "n",
        #""userMode":{"action":"enable","mode":{"id":"unknown","name":"Missing","isEnabled":true}}"#,
        passthrough: true,
      ),
      builtin("disabled", "t", #""commandLine":{"action":{"argument":{"contents":""}}}"#)
        .replacingOccurrences(of: #""id":"disabled""#, with: #""id":"disabled","disabled":true"#),
    ])
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["repeat"])
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    for (id, key) in [("record", "q"), ("remove", "r"), ("switcher", "w"), ("missing", "n"), ("disabled", "t")] {
      let code = try #require(layout.keyCode(for: key))
      let signature = KeyboardTriggers.Signature(keyCode: UInt16(code), flags: CGEventFlags.maskNonCoalesced.rawValue)
      #expect(session.keyDown(signature, isRepeat: false, bundle: scope).disposition == .passThrough)
      session.keyUp()
      let failure: ServiceIPC.Failure = id == "disabled" ? .workflowDisabled : .unsupportedWorkflow
      await #expect(throws: failure) { try await runner.run(id, origin: .keyboardTrigger(processIdentifier: 1)) }
    }
    let key = try #require(routes["repeat"]?.keys.first?.signature)
    let decision = session.keyDown(key, isRepeat: false, bundle: scope)
    guard case let .exact(id) = decision.match else { Issue.record("Expected Repeat Last"); return }

    #expect(decision.disposition == .suppress)
    #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: 1)) == .noOp)
    #expect(runner.legacyUserModes.enabledModes.isEmpty)
  }

  @Test func `import review and original keyboard dispatch preserve the whole scoped family`() async throws {
    let (layout, approved) = try await navigationFixture()
    let active = try #require(approved.file)
    let routes = active.approvedImportedKeyboardRoutes(layout: layout)
    let one = try #require(routes["one"]).keys.map(\.signature)
    let two = try #require(routes["two"]).keys.map(\.signature)
    let single = try #require(routes["single"]?.keys.first?.signature)
    #expect(one.count == 3 && two.count == 3)
    var session = try navigationSession(layout: layout, active: active, one: one)
    let finish = session.keyDown(one[2], isRepeat: false, bundle: scope)
    #expect(finish.match == .exact("one") && finish.disposition == .suppress)
    #expect(session.keyDown(one[2], isRepeat: true, bundle: scope).match == .noMatch)
    #expect(session.keyDown(one[2], isRepeat: true, bundle: scope).disposition == .suppress)
    session.keyUp()
    #expect(session.keyDown(one[2], isRepeat: true, bundle: scope).disposition == .passThrough)
    #expect(session.keyDown(two[0], isRepeat: false, bundle: scope).match == .partial)
    let fallback = session.keyDown(single, isRepeat: false, bundle: scope)
    #expect(fallback.match == .exact("single") && fallback.immediateReplay == nil)
    #expect(session.keyDown(two[0], isRepeat: false, bundle: scope).match == .partial)
    let escape = KeyboardTriggers.Signature(keyCode: UInt16(kVK_Escape), flags: CGEventFlags.maskNonCoalesced.rawValue)
    #expect(session.keyDown(escape, isRepeat: false, bundle: scope).disposition == .suppress)
    #expect(session.keyDown(two[1], isRepeat: false, bundle: scope).match == .noMatch)
    for key in two.dropLast() {
      #expect(session.keyDown(key, isRepeat: false, bundle: scope).match == .partial)
      session.keyUp()
    }
    let last = try #require(two.last)
    #expect(session.keyDown(last, isRepeat: false, bundle: scope).match == .exact("two"))
    var paths: [String] = []
    let runner = ServiceRunner(runApplication: { _, _, _ in
      Issue.record("Used bundle-ID lookup"); return false
    }, openOriginalApplication: { url, _ in paths.append(url.path); return true }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let pid = try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier)
    if case let .exact(id) = finish.match {
      #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
    }
    #expect(paths == ["/System/Library/CoreServices/Finder.app"])
    var conflicting = active
    // An edit after import cannot install a reviewed branch alongside a changed sibling.
    conflicting.configurations[0].groups[0].workflows[2].trigger = try active.workflowForRun("one").trigger
    #expect(Set(conflicting.approvedImportedKeyboardRoutes(layout: layout).keys) == ["single"])
  }

  private func navigationFixture() async throws -> (KeyCodeSystem.Layout.ShortcutLookup, ConfigurationDocument) {
    let draft = try await imported([
      row("single", #"{"key":"g","modifiers":["@"]}"#),
      row("one", space + #",{"key":"/"},{"key":"d"}"#),
      row("two", space + #",{"key":","},{"key":","}"#),
    ])
    let file = try #require(draft.document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(draft.requiresSeparateActivationReview && file.requiresActivationReview)
    #expect(KeyboardActivation.importedSession(file: file, layout: layout) == nil)
    let review = file.activationReview()
    #expect(review.runnableWorkflows.compactMap(\.importedKeyboardRoute).count == 3)
    #expect(review.legacyTriggerWorkflows.isEmpty)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    return (layout, approved)
  }

  private func navigationSession(
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    active: ConfigurationFile,
    one: [KeyboardTriggers.Signature],
  ) throws -> KeyboardTriggers.OriginalKeyboardSession {
    #expect(one.first == .init(
      keyCode: UInt16(kVK_Space),
      flags: CGEventFlags([.maskNonCoalesced, .maskSecondaryFn]).rawValue,
    ))
    #expect(try active.workflowForRun("one").trigger?.source.contains(#""key":"/""#) == true)
    var session = try #require(KeyboardActivation.importedSession(file: active, layout: layout))
    #expect(session.keyDown(one[0], isRepeat: false, bundle: "org.example.Other").disposition == .passThrough)
    #expect(session.keyDown(one[0], isRepeat: false, bundle: scope).match == .partial)
    #expect(session.keyDown(one[1], isRepeat: false, bundle: "org.example.Other").disposition == .passThrough)
    #expect(session.keyDown(one[2], isRepeat: false, bundle: scope).match == .noMatch)
    #expect(session.keyDown(one[0], isRepeat: false, bundle: scope).disposition == .suppress)
    session.keyUp()
    #expect(session.keyDown(one[1], isRepeat: false, bundle: scope).match == .partial)
    session.keyUp()
    return session
  }

  private final class NavigationState {
    var secure = false
    var calls = 0
    var valid: (() -> Bool)?
  }

  private func navigationRunner(
    app: NSRunningApplication,
    action: String,
    state: NavigationState,
  ) -> ServiceRunner {
    ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      secureInput: { state.secure },
      presentMacros: { _, remove, target, window, check in
        #expect(remove == (action == "remove") && target == app && window == 7 && check())
        state.calls += 1
        state.valid = check
        return nil
      },
      openEditor: {},
    )
  }

  private func navigationKeyboard(
    app: NSRunningApplication,
    state: NavigationState,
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
      secureInput: { state.secure },
      frontWindow: { _ in 7 },
      postReplay: { _, _ in Issue.record("Unexpected replay") },
    )
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    return try (keyboard, #require(tap))
  }

  private func bindNavigationWindow(
    approved: ConfigurationDocument,
    runner: ServiceRunner,
    origin: WorkflowRuntime.Origin,
    keyboard: KeyboardActivation,
  ) {
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected fallback") },
      runWindow: { id, target, window in
        do { _ = try await runner.run(
          id,
          origin: origin,
          matchedApplication: target,
          matchedWindowID: window,
        ) } catch { Issue.record(error) }
      },
    )
  }

  private func verifyNavigationKeys(
    context: MachPortSystem.EventTap.Context,
    route: ConfigurationFile.ImportedKeyboardRoute,
    runner: ServiceRunner,
    state: NavigationState,
  ) async throws {
    let key = route.keys[0]
    func press(_ flags: CGEventFlags, pid: Int64 = 0) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = flags
      event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
      let consumed = context.deliver(type: .keyDown, event: event) == nil
      event.type = .keyUp
      _ = context.deliver(type: .keyUp, event: event)
      return consumed
    }
    let right = CGEventFlags(rawValue: key.flags)
    #expect(try !press([
      .maskNonCoalesced,
      KeyboardTriggers.Modifier.leftOption.flags,
      KeyboardTriggers.Modifier.leftCommand.flags,
    ]))
    #expect(try !press(right, pid: 42))
    state.secure = true
    #expect(try !press(right))
    state.secure = false
    #expect(try press(right))
    let end = ContinuousClock.now + .seconds(1)
    while state.calls == 0, ContinuousClock.now < end { await Task.yield() }
    #expect(state.calls == 1 && state.valid?() == true)
    runner.setWorkflowsEnabled(false)
    runner.setWorkflowsEnabled(true)
    #expect(state.valid?() == false)
  }
}
