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
  func sharedLeaderDocument(bundle: String, dir: URL) async throws -> ConfigurationDocument {
    let folder = #"{"openCommand":{"path":"\#(dir.path)","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let owner = row("owner", space + #",{"key":"c"},{"key":"b"}"#, command: folder)
    let leaf = row("leaf", space + #",{"key":"c"},{"key":"d"}"#, command: menu)
    let local = row("local", space + #",{"key":"e"}"#, command: menu)
    let conflict = row("conflict", space + #",{"key":"c"}"#, command: menu)
    let leader = row(
      "leader",
      #"{"key":"c"},{"key":"f"}"#,
      command: #"{"openCommand":{"path":"https://example.invalid","meta":{"id":"url","name":"Open","enabled":true}}}"#,
      options: #""leaderKey":true,"allowRepeat":false,"#,
    )
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Global","workflows":[\#(owner),\#(leaf)]},{"id":"s",\#
    "name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"workflows":[\#(local),\#(leader)]},\#
    {"id":"o","name":"Other","rule":{"allowedBundleIdentifiers":["org.example.Other"]},"workflows":[\#(conflict)]}]}]
    """#
    let url = dir.appending(path: "source.json")
    try Data(source.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    #expect(draft.file?.hasImportedKeyboardRoutes == false)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let edited = try await ConfigurationWriter.prepareEdit(in: draft) {
      try $0.importOriginalKeyboardTriggers(in: "s", layout: layout)
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
      try $0.importOriginalKeyboardTriggers(in: "s", layout: layout)
    }
    return try await ConfigurationWriter.prepareActivationApproval(in: edited.document).document
  }

  @Test func `a global menu completes an owned sequence but cannot arm it`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let approved = try await sharedLeaderDocument(bundle: bundle, dir: dir)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let route = try reviewedLeaderRoute(bundle: bundle, approved: approved, layout: layout)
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
      run: { _, _ in Issue.record("Unexpected fallback") },
      runMatchedMenu: { id, target in
        #expect(target == app)
        picks.append(id)
      },
    )
    let context = try #require(tap)
    for (index, key) in route.keys.enumerated() {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      for press in 0 ... (index == 2 ? 1 : 0) {
        event.setIntegerValueField(.keyboardEventAutorepeat, value: Int64(press))
        #expect(context.deliver(type: .keyDown, event: event) == nil)
        if index == 2 {
          let deadline = ContinuousClock.now + .seconds(2)
          while picks.count <= press, ContinuousClock.now < deadline { await Task.yield() }
        }
      }
      event.type = .keyUp
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      #expect(context.deliver(type: .keyUp, event: event) == nil)
    }
    #expect(picks == ["leaf", "leaf"])
  }

  private func reviewedLeaderRoute(
    bundle: String,
    approved: ConfigurationDocument,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws -> ConfigurationFile.ImportedKeyboardRoute {
    var rules: [KeyboardTriggers.Rule] = []
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let route = try #require(routes["leaf"])
    #expect(routes["leader"]?.leaderKey == true)
    #expect(route.sharedMenuLeaf == true && route.dispatchesRepeat == true)
    #expect(route.matchesScope(bundle))
    #expect(!route.matchesScope("org.example.Other"))
    var previous = try #require(approved.file)
    var narrow = route
    narrow.excludedBundleIdentifiers = [bundle, "org.example.Other"].sorted()
    previous.configurations[0].groups[0].workflows[1].importedKeyboardRoute = narrow
    #expect(previous.approvedImportedKeyboardRoutes(layout: layout)["leaf"] == narrow)
    try previous.importOriginalKeyboardTriggers(in: "g", layout: layout)
    #expect(previous.requiresActivationReview)
    #expect(previous.configurations[0].groups[0].workflows[1].importedKeyboardRoute == route)
    var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    let root = route.keys[0].signature
    #expect(session
      .receiveDecision(root, at: .zero, frontmostBundleIdentifier: bundle, canRunWorkflow: { $0 == "leaf" })
      .disposition == .passThrough)
    #expect(session.receiveDecision(root, at: .zero, frontmostBundleIdentifier: "org.example.Other")
      .disposition == .passThrough)
    let localKey = try #require(routes["local"]?.keys.last?.signature)
    #expect(session.receiveDecision(root, at: .zero, frontmostBundleIdentifier: bundle).match == .partial)
    #expect(session.receiveDecision(localKey, at: .zero, frontmostBundleIdentifier: bundle).match == .exact("local"))
    for key in route.keys.prefix(2) {
      #expect(session.receiveDecision(key.signature, at: .zero, frontmostBundleIdentifier: bundle).match == .partial)
    }
    #expect(session.receiveDecision(
      route.keys[2].signature,
      at: .zero,
      frontmostBundleIdentifier: bundle,
      canRunWorkflow: { $0 != "leaf" },
    )
    .match == .unavailable)
    let folderKeys = try #require(routes["owner"]?.keys)
    for key in folderKeys.prefix(2) {
      #expect(session.receiveDecision(key.signature, at: .zero, frontmostBundleIdentifier: bundle).match == .partial)
    }
    #expect(session.receiveDecision(folderKeys[2].signature, at: .zero, frontmostBundleIdentifier: bundle)
      .match == .unavailable)
    for key in route.keys.prefix(2) {
      #expect(session.receiveDecision(key.signature, at: .zero, frontmostBundleIdentifier: "org.example.Global")
        .match == .partial)
    }
    #expect(session.receiveDecision(route.keys[2].signature, at: .zero, frontmostBundleIdentifier: "org.example.Global")
      .match == .exact("leaf"))
    return route
  }

  func playbackKeyboard(
    _ app: NSRunningApplication,
    post: @escaping (CGEvent) -> Void = { _ in Issue.record("Unexpected keyboard output") },
    buttonWindow: @escaping (pid_t) -> CGWindowID? = { _ in nil },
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
      frontWindow: buttonWindow,
      postReplay: { _, _ in Issue.record("Unexpected replay") },
      postPlaybackEvent: { event, _, _ in post(event) },
    )
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    return try (keyboard, #require(tap))
  }

  @Test(arguments: ["success", "incoming", "timed", "submit", "noRepeat"])
  func `double modified chord plays edges only inside the global replacement exclusion`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let rows = doubleChordRows(scenario: scenario)
    let draft = try await imported(rows, bundle: bundle)
    var file = try #require(draft.document.file)
    var single = file.configurations[0].groups[0].workflows.removeLast()
    single.importedKeyboardRoute = nil
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [single],
    ))
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["single"]?.excludedBundleIdentifiers == [bundle])
    guard scenario == "success" else {
      #expect(routes["double"] == nil)
      return
    }

    let route = try #require(routes["double"])
    #expect(route.usesPlaybackEdges && route.claimsSharedPrefix == true && route.allowedBundles == [bundle])
    try verifySharedPlaybackEdges(app: app, route: route, file: file)
    file.configurations[0].groups[1].workflows[0].importedKeyboardRoute = nil
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["double"] == nil)
  }

  private func doubleChordRows(
    scenario: String,
  ) -> [String] {
    let key = #"{"key":"f","modifiers":["~"]}"#
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,\#
    "keyboardShortcuts":[{"key":"\#(scenario == "submit" ? "↩" : "a")","modifiers":["$","@"]}]}}},\#
    "meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let replacement = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"b"}]}}},\#
    "meta":{"id":"replace","enabled":true,"name":"Global"}}}
    """#
    let once = #""allowRepeat":false,"#
    let options = scenario == "timed" ? #""holdDuration":0.05,"# : scenario == "noRepeat" ? once : ""
    var rows = [row("double", key + "," + key, command: output, options: options)]
    if scenario == "incoming" { rows.append(row("incoming", space + "," + key, command: #"{"futureCommand":{}}"#)) }
    rows.append(row("single", key, command: replacement, options: once))
    return rows
  }

  private func verifySharedPlaybackEdges(
    app: NSRunningApplication,
    route: ConfigurationFile.ImportedKeyboardRoute,
    file: ConfigurationFile,
  ) throws {
    var posted: [CGEvent] = []
    let (keyboard, tap) = try playbackKeyboard(app) { posted.append($0) }
    defer { keyboard.stop(); keyboard.stopRemapping() }
    try keyboard.replace(
      from: ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected queued action") },
    )
    for (index, stroke) in route.keys.enumerated() {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true))
      event.flags = .init(rawValue: stroke.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      event.type = .keyUp
      #expect(tap.deliver(type: .keyUp, event: event) == nil)
      if index == 0 { #expect(posted.isEmpty) }
    }
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyUp])
    #expect(posted.allSatisfy { $0.flags.contains([.maskShift, .maskCommand]) })
  }
}
