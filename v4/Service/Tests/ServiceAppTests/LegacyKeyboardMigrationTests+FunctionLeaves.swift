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
  func globalFunctionLeaves(directory: URL) async throws -> ConfigurationFile {
    var file = try await functionLeafFile(directory: directory)
    file = configureFunctionOwner(file: file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    for owned in [false, true] {
      if owned { try file.importOriginalKeyboardTriggers(in: "owner", layout: layout) }
      file.requiresActivationReview = false
      var rules: [KeyboardTriggers.Rule] = []
      let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
      #expect(routes["submit"] == nil)
      #expect(routes["plainSubmit"] == nil && routes["repeatBulk"] == nil)
      #expect(routes["earlier"] == nil)
      #expect(routes["edges"]?.usesPlaybackEdges == true)
      #expect(routes["fill"]?.systemAction == "fillAllOpenWindows")
      #expect(routes["tidy"]?.reviewedTidy?.rules.map(\.tiling) == [.left, .right])
      #expect(routes["tidy"]?.reviewedTidy?.planID == "plan")
      let tidy = try #require(file.configurations[0].groups.flatMap(\.workflows).first { $0.id == "tidy" })
      #expect(tidy.commands.first?.legacyPayload == nil)
      #expect(routes["repeatTidy"] == nil && routes["concurrentTidy"] == nil)
      #expect(routes["dismiss"]?.sharedDismissal?.id == "dismiss")
      #expect(routes["leaf"]?.guardedSharedPlayback == true)
      #expect(routes["open"]?.sharedOpenNotification?.id == "open")
      #expect(routes["open"]?.keys.last?.code == 36)
      #expect(routes["details"]?.sharedOpenNotificationDetails?.id == "details")
      for id in ["leaf", "dismiss", "open", "details", "edges", "fill", "tidy"] {
        let keys = try #require(routes[id]?.keys)
        var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
        let first = session.receive(keys[0].signature, at: .zero, frontmostBundleIdentifier: scope)
        #expect(first == (owned ? .partial : .noMatch))
        if owned {
          for key in keys.dropFirst().dropLast() {
            #expect(session.receive(key.signature, at: .zero, frontmostBundleIdentifier: scope) == .partial)
          }
          #expect(session
            .receive(keys[keys.count - 1].signature, at: .zero, frontmostBundleIdentifier: scope) == .exact(id))
        }
      }
    }
    return file
  }

  @Test(arguments: ["menu", "window", "play", "repeat"])
  func `busy shortcuts consume other mapped presses without capturing unrelated input`(first: String) async throws {
    let app = RepeatTestApplication()
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let button = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},\#
    "properties":["description"],"value":"Fixture"}],"meta":{"id":"press","enabled":true,"name":"Press"}}}
    """#
    let play = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a",\#
    "modifiers":["r$"]},{"key":"b"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let once = #""allowRepeat":false,"#
    let draft = try await imported([
      row("menu", #"{"key":"g","modifiers":["r@"]}"#, command: menu, options: once),
      row("window", #"{"key":"i","modifiers":["r@"]}"#, command: button),
      row("play", #"{"key":"j","modifiers":["r@"]}"#, command: play, options: once),
      row("pass", #"{"key":"⎋"}"#, command: menu, options: once + #""passthrough":true,"#),
    ], bundle: app.bundleIdentifier)
    try await verifyFunctionLeafDispatch(app: app, draft: draft, first: first)
  }

  private func verifyFunctionLeafDispatch(
    app: RepeatTestApplication,
    draft: ConfigurationWriter.LegacyImport,
    first: String,
  ) async throws {
    var file = try #require(draft.document.file)
    let global = try await globalFunctionLeaves(directory: FileManager.default.temporaryDirectory)
    let repeatRow = try #require(global.configurations[0].groups[0].workflows.first { $0.id == "repeat" })
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [repeatRow],
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    try #require(Set(routes.keys) == ["menu", "window", "play", "repeat", "pass"])
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in 42 })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var calls: [String] = []
    try keyboard.replace(
      from: ConfigurationReader.parse(file.encoded()),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, _ in calls.append(id) },
      runMatchedMenu: { id, _ in calls.append(id) },
      runWindow: { id, _, _ in calls.append(id) },
    )
    func press(_ id: String, plain: Bool = false, initial: Bool = false) throws {
      let key = try #require(routes[id]?.keys.first)
      let shouldPass = plain || id == "pass"
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = plain ? .maskNonCoalesced : .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let forwarded = tap.deliver(type: event.type, event: event) != nil
        if down || !initial { try #require(forwarded == shouldPass, "\(first) → \(id), down: \(down)") }
      }
    }
    try press(first, initial: true)
    for _ in 0 ..< 16 {
      for id in ["menu", "window", "play", "repeat", "pass"] where id != first { try press(id) }
      try press("menu", plain: true)
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while calls.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(calls == [first])
  }

  @Test func `repeat rejects a reused PID between the keypress and dispatch`() async throws {
    let file = try await globalFunctionLeaves(directory: FileManager.default.temporaryDirectory)
    let key = try #require(file.approvedImportedKeyboardRoutes(layout: .current())["repeat"]?.keys.first)
    var app = RepeatTestApplication()
    var tap: MachPortSystem.EventTap.Context?
    var checks = 0
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }),
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { checks += 1; return true }, secureInput: { false })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    var calls = [String]()
    try keyboard.replace(
      from: ConfigurationReader.parse(file.encoded()),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, _ in calls.append(id) },
    )
    let sink = try #require(tap)
    for swap in [true, false] {
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let result = sink.deliver(type: event.type, event: event)
        if down { #expect(result == nil) }
      }
      if swap { app = RepeatTestApplication() }
      let before = checks
      let deadline = ContinuousClock.now + .seconds(1)
      while checks == before, ContinuousClock.now < deadline { await Task.yield() }
      try #require(checks > before)
      #expect(calls == (swap ? [] : ["repeat"]))
    }
  }

  private func plainFunctionRows(
    plain: String,
    bulk: String,
    tidy: String,
    output: String,
    options: String,
  ) -> [String] {
    [
      row("fill", plain + #"{"key":"f"}"#, command: bulk, options: options),
      row(
        "minimize",
        plain + #"{"key":"m"}"#,
        command: bulk.replacingOccurrences(of: "fill", with: "minimize"),
        options: options,
      ),
      row("repeatBulk", plain + #"{"key":"b"}"#, command: bulk),
      row("tidy", plain + #"{"key":"z"}"#, command: tidy, options: options).replacingOccurrences(
        of: #""name":"Open""#,
        with: #""name":"Open","execution":"serial""#,
      ),
      row("repeatTidy", plain + #"{"key":"t"}"#, command: tidy).replacingOccurrences(
        of: #""name":"Open""#,
        with: #""name":"Open","execution":"serial""#,
      ),
      row("concurrentTidy", plain + #"{"key":"c"}"#, command: tidy, options: options),
      row("earlier", plain + #"{"key":"d"},{"key":"d"}"#, command: output, options: options),
      row(
        "edges",
        plain + #"{"key":"d"},{"key":"d"}"#,
        command: #"""
        {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"org.example.Other",\#
        "bundleName":"Other","displayName":"Other","path":"/Applications/Other.app"},"meta":{"id":"disabled",\#
        "name":"Other","enabled":false}}},
        """# +
          output,
      ),
      row("plainSubmit", plain + #"{"key":"s"}"#, command: output.replacingOccurrences(of: #""a""#, with: #""↩""#)),
    ]
  }

  private func functionLeafFile(
    directory: URL,
  ) async throws -> ConfigurationFile {
    let folder = #"{"openCommand":{"path":"\#(directory.path)","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    let branch = space + #",{"key":"n","modifiers":["fn"]},"#
    let plain = space + #",{"key":"p"},"#
    let bulk = #"{"systemCommand":{"kind":"fillAllOpenWindows","meta":{"id":"fill","name":"Fill","enabled":true}}}"#
    let tidy = #"""
    {"bundledCommand":{"kind":{"tidy":{"command":{"id":"plan","rules":[{"bundleIdentifier":"org.example.One",\#
    "tiling":"left"},{"bundleIdentifier":"org.example.One","tiling":"right"}]}}},"meta":{"id":"tidy","enabled":true,\#
    "name":"Tidy"}}}
    """#
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a",\#
    "modifiers":["fn"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let options = #""allowRepeat":false,"#
    let draft = try await imported([
      row("folder", space + #",{"key":"f"},{"key":"a"}"#, command: folder),
      row("leaf", branch + #"{"key":"n","modifiers":["fn"]}"#, command: output, options: options),
      row("dismiss", branch + #"{"key":"d","modifiers":["fn"]}"#, command: #"{"futureCommand":{}}"#, options: options),
      row("open", branch + #"{"key":"↩","modifiers":["fn"]}"#, command: #"{"futureCommand":{}}"#, options: options),
      row("details", branch + #"{"key":"p","modifiers":["fn"]}"#, command: #"{"futureCommand":{}}"#, options: options),
      row(
        "repeat",
        #"{"key":".","modifiers":["fn"]}"#,
        command: #"""
        {"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"repeat-step","name":"Repeat",\#
        "enabled":true}}}
        """#,
        options: options,
      ),
      row(
        "submit",
        branch + #"{"key":"s","modifiers":["fn"]}"#,
        command: output.replacingOccurrences(of: #""a""#, with: #""↩""#),
        options: options,
      ),
    ] + plainFunctionRows(plain: plain, bulk: bulk, tidy: tidy, output: output, options: options))
    return try #require(draft.document.file)
  }

  private func configureFunctionOwner(
    file: ConfigurationFile,
  ) -> ConfigurationFile {
    var file = file
    file.configurations[0].groups[0].rule = nil
    let owner = file.configurations[0].groups[0].workflows.removeFirst()
    file.configurations[0].groups.append(.init(
      id: "owner",
      name: "Owner",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [owner],
    ))
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["g"]
    file.configurations[0].groups[0].workflows[1].commands = [.init(
      id: "dismiss",
      name: "Dismiss",
      isEnabled: true,
      kind: "systemCommand",
      content: .dismissNotification(.init(id: "dismiss", name: "Dismiss")),
    )]
    file.configurations[0].groups[0].workflows[2].commands = [.init(
      id: "open",
      name: "Open",
      isEnabled: true,
      kind: "systemCommand",
      content: .openNotification(.init(id: "open", name: "Open")),
    )]
    file.configurations[0].groups[0].workflows[3].commands = [.init(
      id: "details",
      name: "Details",
      isEnabled: true,
      kind: "systemCommand",
      content: .openNotificationDetails(.init(id: "details", name: "Details")),
    )]
    file.configurations[0].groups[0].workflows[4].importedKeyboardRoute = nil
    return file
  }
}
