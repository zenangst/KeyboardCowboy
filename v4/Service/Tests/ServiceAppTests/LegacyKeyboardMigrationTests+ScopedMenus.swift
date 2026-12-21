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
  @Test(arguments: [false, true])
  func `scoped menu notifies only after a successful selection`(picked: Bool) async throws {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Done","enabled":true,"notification":"capsule"},\#
    "tokens":[{"menuItem":{"name":"Edit"}},{"menuItem":{"name":"Copy Link"}}]}}
    """#
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let draft = try await imported([row("menu", #"{"key":"s","modifiers":["r@"]}"#, command: menu)], bundle: bundle)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    var events: [SavedCommandNotification.Event] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      presentNotification: { _, event in events.append(event); return true },
      pickOriginalMenuBar: { _, _ in picked },
      openEditor: {},
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let result = try await runner.run(
      "menu",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    )
    #expect(result == (picked ? .succeeded : .noOp))
    #expect(events == (picked ? [.success("Done")] : []))
  }

  @Test(arguments: ["", #""allowRepeat":true,"#, #""allowRepeat":false,"#])
  func `scoped menu dispatches once to the captured application regardless of saved repeat`(
    options: String,
  ) async throws {
    let (app, approved) = try await scopedMenuFixture(options: options)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["menu"])
    let signature = try #require(route.keys.first?.signature)
    var picks: [(Command.MenuBar, NSRunningApplication)] = []
    let runner = ServiceRunner(
      frontmostApplication: { NSRunningApplication(processIdentifier: app.processIdentifier) },
      hasAccessibility: { true },
      isApplicationRunning: { _ in true },
      pickOriginalMenuBar: { command, target in
        picks.append((command, target))
        return true
      },
      openEditor: {},
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    #expect(try await runner.run(
      "menu",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    ) == .succeeded)
    #expect(picks.count == 1)
    picks.removeAll()

    let (keyboard, context) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    try await bindScopedMenu(approved: approved, runner: runner, keyboard: keyboard)
    try pressBusyMenu(signature: signature, context: context)
    let deadline = ContinuousClock.now + .seconds(2)
    while picks.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(picks.count == 1)
    #expect(picks.first?.0.tokens == [.menuItem(name: "File"), .menuItems(name: "Choose", fallbackName: "Select")])
    #expect(picks.first?.1 == app)

    try await verifyMenuTargetLoss(app: app, approved: approved, pickCount: { picks.count })
    #expect(try await runner.run(
      "menu",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    ) == .succeeded)
    #expect(picks.count == 2)
  }

  private func bindScopedMenu(
    approved: ConfigurationDocument,
    runner: ServiceRunner,
    keyboard: KeyboardActivation,
  ) async throws {
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, pid in
        do {
          #expect(try await runner
            .run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
        } catch { Issue.record(error) }
      }, runMatchedMenu: { id, target in
        do {
          #expect(try await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
            matchedApplication: target,
          ) == .succeeded)
        } catch { Issue.record(error) }
      },
    )
  }

  private func switchedMenuRunner(
    app: NSRunningApplication,
  ) async throws -> ServiceRunner {
    try await Task.sleep(for: .milliseconds(50))
    let otherApp = try #require(NSWorkspace.shared
      .runningApplications
      .first { $0.processIdentifier != app.processIdentifier && !$0.isTerminated })
    return ServiceRunner(
      frontmostApplication: { otherApp },
      hasAccessibility: { true },
      pickOriginalMenuBar: { _, _ in
        Issue.record("Picked after app switch"); return true
      },
      openEditor: {},
    )
  }

  @Test(arguments: [true, false], [true, false])
  func `reviewed menus preserve passthrough repeat and prefix timing`(repeats: Bool, passthrough: Bool) async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    var file = try await passthroughMenuFile(bundle: bundle, repeats: repeats, passthrough: passthrough)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    #expect(file.requiresActivationReview)
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
      .document
    file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["exact", "prefix"])
    let exact = try #require(routes["exact"])
    #expect(exact.menuHoldDuration == (passthrough ? nil : 0.1) && exact.prefixHoldMilliseconds == nil)
    #expect((exact.menuPassthrough == true) == passthrough)
    #expect((exact.dispatchesRepeat == true) == repeats)
    if passthrough {
      var stale = file
      stale.configurations[0].groups[0].workflows[0].importedKeyboardRoute?.menuPassthrough = nil
      #expect(stale.approvedImportedKeyboardRoutes(layout: layout)["exact"] == nil)
    }
    let prefix = try #require(routes["prefix"])
    let delay = try #require(prefix.prefixHoldMilliseconds)
    #expect(delay == Int(0.1 * 1.15 * 1000))
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(exact.keys[0].signature, isRepeat: false, bundle: "org.example.Other").match == .noMatch)
    let root = prefix.keys[0].signature
    if exact.keys[0].code == kVK_Escape {
      #expect(session.keyDown(root, isRepeat: false, bundle: bundle, at: .zero).match == .partial)
      let cancel = session.keyDown(exact.keys[0].signature, isRepeat: false, bundle: bundle, at: .seconds(1))
      #expect(cancel.match == .noMatch && cancel.disposition == .suppress)
    }
    #expect(session.keyDown(root, isRepeat: false, bundle: bundle, at: .zero).match == .partial)
    #expect(session.keyUp(root, at: .milliseconds(delay - 1)).replayTaps == [root])
    #expect(session.keyDown(root, isRepeat: false, bundle: bundle, at: .seconds(1)).match == .partial)
    #expect(session.keyDown(
      prefix.keys[1].signature,
      isRepeat: false,
      bundle: bundle,
      at: .seconds(1) + .milliseconds(delay),
    )
    .match == .exact("prefix"))

    try await verifyPassthroughMenu(
      app: app, approved: approved, exact: exact, repeats: repeats, passthrough: passthrough,
    )
  }

  private func passthroughMenuFile(
    bundle: String,
    repeats: Bool,
    passthrough: Bool,
  ) async throws -> ConfigurationFile {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let chord = passthrough && !repeats ? #"{"key":"⎋"}"# : #"{"key":"g","modifiers":["r@"]}"#
    let options = (passthrough ? #""passthrough":true,"# : #""holdDuration":0.1,"#) +
      (repeats ? "" : #""allowRepeat":false,"#)
    let draft = try await imported([
      row("exact", chord, command: menu, options: options),
      row("prefix", #"{"key":"b"},{"key":"c"}"#, command: menu, options: #""holdDuration":0.1,"allowRepeat":false,"#),
      row("invalid", #"{"key":"v","modifiers":["@"]}"#, command: menu, options: #""holdDuration":true,"#),
      row(
        "pass",
        #"{"key":"x","modifiers":["@"]}"#,
        command: menu,
        options: #""holdDuration":0.1,"passthrough":true,"#,
      ),
      row("numeric", #"{"key":"z","modifiers":["@"]}"#, command: menu, options: #""passthrough":1,"#),
    ], bundle: bundle)
    var file = try #require(draft.document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    return file
  }

  private func verifyPassthroughMenu(
    app: NSRunningApplication,
    approved: ConfigurationDocument,
    exact: ConfigurationFile.ImportedKeyboardRoute,
    repeats: Bool,
    passthrough: Bool,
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
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var picks: [String] = []
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing captured target") },
      runMatchedMenu: { id, target in
        #expect(target == app)
        picks.append(id)
      },
    )
    let context = try #require(tap)
    let key = exact.keys[0]
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    for index in 0 ... 1 {
      event.setIntegerValueField(.keyboardEventAutorepeat, value: Int64(index))
      let forwarded = context.deliver(type: .keyDown, event: event)
      if passthrough, index == 0 {
        #expect(forwarded === event)
      } else { #expect(forwarded == nil) }
      let deadline = ContinuousClock.now + .seconds(2)
      while picks.count <= index, index == 0 || repeats, ContinuousClock.now < deadline { await Task.yield() }
    }
    event.type = .keyUp
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    let release = context.deliver(type: .keyUp, event: event)
    if passthrough { #expect(release === event) }
    await Task.yield()
    #expect(picks == (repeats ? ["exact", "exact"] : ["exact"]))
  }

  private func scopedMenuFixture(
    options: String,
  ) async throws -> (NSRunningApplication, ConfigurationDocument) {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItems":{"name":"Choose","fallbackName":"Select"}}]}}
    """#
    let key = #"{"key":"g","modifiers":["@"]}"#
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let fixture = row("menu", key, command: menu, options: options)
    let draft = try await imported([fixture], bundle: bundle)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(draft.document.file?.approvedImportedKeyboardRoutes(layout: layout).isEmpty == true)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["menu"])
    let workflow = try #require(file.configurations.flatMap(\.groups).flatMap(\.workflows).first { $0.id == "menu" })
    #expect(workflow.originalMenuBar != nil)
    #expect(workflow.importedKeyboardRoute == route)
    #expect(route.dispatchesRepeat != true)
    return (app, approved)
  }

  private func pressBusyMenu(
    signature: KeyboardTriggers.Signature,
    context: MachPortSystem.EventTap.Context,
  ) throws {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: signature.keyCode, keyDown: true))
    event.flags = CGEventFlags(rawValue: signature.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(context.deliver(type: .keyDown, event: event) == nil)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(context.deliver(type: .keyDown, event: event) == nil)
    event.type = .keyUp
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    #expect(context.deliver(type: .keyUp, event: event) != nil)
    // The first menu is pending. Neither a rapid re-press nor its release belongs to the app.
    for _ in 0 ..< 64 {
      event.type = .keyDown
      try #require(context.deliver(type: .keyDown, event: event) == nil)
      event.type = .keyUp
      try #require(context.deliver(type: .keyUp, event: event) == nil)
    }
  }

  private func verifyMenuTargetLoss(
    app: NSRunningApplication,
    approved: ConfigurationDocument,
    pickCount: () -> Int,
  ) async throws {
    let switchedRunner = try await switchedMenuRunner(app: app)
    defer { switchedRunner.stop() }
    switchedRunner.loadConfiguration(approved)
    #expect(try await switchedRunner.run(
      "menu",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    ) == .noOp)
    #expect(pickCount() == 1)
    let noFrontmostRunner = ServiceRunner(
      frontmostApplication: { nil },
      hasAccessibility: { true },
      pickOriginalMenuBar: { _, _ in
        Issue.record("Picked with no frontmost app"); return true
      },
      openEditor: {},
    )
    defer { noFrontmostRunner.stop() }
    noFrontmostRunner.loadConfiguration(approved)
    #expect(try await noFrontmostRunner.run(
      "menu",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    ) == .noOp)
    #expect(pickCount() == 1)
    let terminatedRunner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      isApplicationRunning: { _ in false },
      pickOriginalMenuBar: { _, _ in
        Issue.record("Picked after process termination"); return true
      },
      openEditor: {},
    )
    defer { terminatedRunner.stop() }
    terminatedRunner.loadConfiguration(approved)
    #expect(try await terminatedRunner.run(
      "menu",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    ) == .noOp)
    #expect(pickCount() == 1)
  }
}
