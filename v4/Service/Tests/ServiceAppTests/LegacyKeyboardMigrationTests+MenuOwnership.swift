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
  @Test(arguments: [1, 2, 3])
  func `scoped menu dispatch preserves ownership of its exact path`(strokes: Int) async throws {
    let sequence = strokes > 1
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try writeMenuOwnershipFixture(bundle: bundle, url: url, strokes: strokes)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    try file.importOriginalKeyboardTriggers(in: "s", layout: layout)
    let draft = try ConfigurationReader.parse(JSONEncoder().encode(file))
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft).document
    file = try #require(approved.file)
    let (open, menuRoute) = try verifyMenuMatcher(
      file: file,
      layout: layout,
      app: app,
      bundle: bundle,
      strokes: strokes,
    )

    try await verifyOwnedMenu(
      app: app,
      approved: approved,
      open: open,
      menuRoute: menuRoute,
      strokes: strokes,
    )

    file.configurations[0].groups[sequence ? 1 : 0].workflows[0].importedKeyboardRoute = nil
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["menu"] == nil)
  }

  private func writeMenuOwnershipFixture(
    bundle: String,
    url: URL,
    strokes: Int,
  ) throws {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Close","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Close"}}]}}
    """#
    let prefix = #"{"key":"a","modifiers":["fn"]},"#
    let leaf = #"{"key":"x","modifiers":["fn"]}"#
    let targets = [row("open", prefix + leaf), row("other", prefix + #"{"key":"z","modifiers":["fn"]}"#)]
    let reserved = row("reserved", prefix + leaf, command: menu)
    let menuPath = switch strokes {
    case 3: prefix + #"{"key":"-"},"# + leaf
    case 2: prefix + leaf
    default: leaf
    }
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Global",\#
    "workflows":[\#(targets.joined(separator: ","))]},{"id":"s","name":"Scoped",\#
    "rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"workflows":[\#(row("menu", menuPath, command: menu))]},\#
    {"id":"r","name":"Other","rule":{"allowedBundleIdentifiers":["org.example.Other"]},"workflows":[\#(reserved)]}]}]
    """#
    try Data(source.utf8).write(to: url)
  }

  @Test func `reviewed HTTPS sequence retains its notification and exact browser`() async throws {
    let browser = #"""
    {"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari",\#
    "path":"/Applications/Safari.app"}
    """#
    let path = "https://example.invalid/a%2Fb?q=x+y#anchor"
    let command = #"""
    {"openCommand":{"application":\#(browser),"path":"\#(path)","meta":{"id":"open","enabled":true,"name":"Example",\#
    "notification":"capsule"}}}
    """#
    let fixture = row("web", #"{"key":"l","modifiers":["fn"]},{"key":"j"}"#, command: command)
    let source = #"""
    [{"id":"config","name":"Example","groups":[{"id":"group","name":"Websites","workflows":[\#(fixture)]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: imported.document).document
    let file = try #require(approved.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["web"])
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(route.keys[0].signature, isRepeat: false, bundle: bundle).match == .partial)
    guard case let .exact(id) = session.keyDown(route.keys[1].signature, isRepeat: false, bundle: bundle).match else {
      Issue.record("Missing HTTPS sequence"); return
    }

    var events: [SavedCommandNotification.Event] = []
    var opened: [Command.Open] = []
    let runner = ServiceRunner(frontmostApplication: { app }, presentNotification: { _, event in
      events.append(event)
      return true
    }, openOriginalDestination: { command in
      opened.append(command)
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
    #expect(opened.count == 1 && opened.first?.path == path && opened.first?.application?
      .path == "/Applications/Safari.app")
    #expect(opened.first?.application?.bundleIdentifier == "com.apple.Safari" && opened.first?.meta
      .notification == .capsule)
    #expect(events == [.success("Example")])

    let missing = source.replacingOccurrences(of: "/Applications/Safari.app", with: "/absent/Example.app")
    for rejected in [missing, source.replacingOccurrences(of: "capsule", with: "unknown")] {
      try Data(rejected.utf8).write(to: url)
      let blocked = try await ConfigurationWriter.prepareLegacyImport(from: url)
      #expect(blocked.document.file?.hasImportedKeyboardRoutes == false)
    }
  }

  @Test(arguments: [
    "javascript:alert(1)",
    "shell://run",
    "/bin/sh",
    "/System/Library/CoreServices/Finder.app",
    "file:///bin/sh",
  ])
  func `executable and custom destinations remain unbound`(path: String) async throws {
    let command = #"{"openCommand":{"path":"\#(path)","meta":{"id":"on","name":"On","enabled":true}}}"#
    let draft = try await imported([row("blocked", space, command: command, options: #""allowRepeat":false,"#)])
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
  }

  @Test func `standalone hide never lends its scoped root to global application sequences`() async throws {
    let bundle = "com.apple.finder"
    let hide = open.replacingOccurrences(of: #""action":"open""#, with: #""action":"hide""#)
    let draft = try await imported([
      row("hide", space, command: hide),
      row("first", space + #",{"key":"a"}"#),
      row("second", space + #",{"key":"b"}"#),
    ], bundle: bundle)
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
    try #require(before.count == 2 && before.values.allSatisfy { !$0.matchesScope(bundle) })
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "hide")
    var after = try file.previewOriginalKeyboardTrigger(at: address, layout: layout).file
    after.requiresActivationReview = false
    let routes = after.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["hide"]?.isStandaloneHide == true)
    #expect(routes.filter { $0.key != "hide" } == before)
  }

  private func verifyMenuMatcher(
    file: ConfigurationFile,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    app: NSRunningApplication,
    bundle: String,
    strokes: Int,
  ) throws -> (ConfigurationFile.ImportedKeyboardRoute, ConfigurationFile.ImportedKeyboardRoute) {
    let sequence = strokes > 1
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let open = try #require(routes["open"])
    #expect(open.claimsSharedPrefix == true)
    let menuRoute = try #require(routes["menu"])
    #expect(menuRoute.requiredSharedContinuations == (sequence ? nil : ["open"]))
    #expect(menuRoute.allowedBundles == [bundle])
    #expect(menuRoute.keys.count == strokes)
    var rules: [KeyboardTriggers.Rule] = []
    _ = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    var matcher = KeyboardActivation.MatchingSession(rules: rules)
    #expect(matcher.decide(open.keys[0].signature, at: .zero, pid: app.processIdentifier, bundleID: bundle)
      .match == .partial)
    if strokes == 3 {
      #expect(matcher.decide(menuRoute.keys[1].signature, at: .zero, pid: app.processIdentifier, bundleID: bundle)
        .match == .partial)
    }
    #expect(matcher.decide(open.keys[1].signature, at: .zero, pid: app.processIdentifier, bundleID: bundle)
      .match == .exact(sequence ? "menu" : "open"))
    matcher.reset()
    #expect(matcher.decide(open.keys[0].signature, at: .zero, pid: app.processIdentifier, bundleID: "org.example.Other")
      .match == .noMatch)
    return (open, menuRoute)
  }

  private func verifyOwnedMenu(
    app: NSRunningApplication,
    approved: ConfigurationDocument,
    open: ConfigurationFile.ImportedKeyboardRoute,
    menuRoute: ConfigurationFile.ImportedKeyboardRoute,
    strokes: Int,
  ) async throws {
    let sequence = strokes > 1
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
    var deliveries: [String] = []
    func bind() {
      keyboard.replace(
        from: approved,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { id, _ in deliveries.append(id) },
        runMatchedMenu: { id, target in
          #expect(target == app)
          deliveries.append(id)
        },
      )
    }
    bind()
    let context = try #require(tap)
    func press(_ key: ConfigurationFile.ImportedKeyboardRoute.Key, repeatDown: Bool = false) throws {
      try pressOwnedKey(key: key, repeatDown: repeatDown, context: context, app: app)
    }
    func waitFor(_ count: Int) async {
      let deadline = ContinuousClock.now + .seconds(1)
      while deliveries.count < count, ContinuousClock.now < deadline { await Task.yield() }
    }
    try press(open.keys[0])
    if strokes == 3 { try press(menuRoute.keys[1]) }
    try press(open.keys[1], repeatDown: sequence)
    await waitFor(1)
    if sequence {
      #expect(deliveries == ["menu"])
    } else {
      #expect(deliveries == ["open"])
      bind()
      try press(open.keys[1], repeatDown: true)
      await waitFor(2)
      #expect(deliveries == ["open", "menu"])
    }
  }

  private func pressOwnedKey(
    key: ConfigurationFile.ImportedKeyboardRoute.Key,
    repeatDown: Bool,
    context: MachPortSystem.EventTap.Context,
    app: NSRunningApplication,
  ) throws {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = CGEventFlags(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(app.processIdentifier))
    #expect(context.deliver(type: .keyDown, event: event) == nil, "\(key.display) must be consumed")
    if repeatDown {
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
      #expect(context.deliver(type: .keyDown, event: event) == nil)
    }
    event.type = .keyUp
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    _ = context.deliver(type: .keyUp, event: event)
  }
}
