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
  @Test(arguments: ["exact", "incoming", "otherScope", "unmodified", "timed", "shadowed", "missing"])
  func `standalone hide requires exact app scope and separate review`(scenario: String) async throws {
    let bundle = "com.apple.finder"
    var command = open.replacingOccurrences(of: #""action":"open""#, with: #""action":"hide""#)
    if scenario == "missing" {
      command = command.replacingOccurrences(
        of: "/System/Library/CoreServices/Finder.app",
        with: "/missing/Fixture.app",
      )
    }
    let keys = scenario == "unmodified" ? #"{"key":"x"}"# : #"{"key":"x","modifiers":["fn"]}"#
    var rows = [row("hide", keys, command: command, options: scenario == "timed" ? #""holdDuration":0.1,"# : "")]
    if scenario == "shadowed" { rows.append(row("later", keys, command: #"{"unknownCommand":{}}"#)) }
    if scenario == "incoming" { rows.append(row("incoming", space + "," + keys, command: #"{"unknownCommand":{}}"#)) }
    let draft = try await imported(rows, bundle: scenario == "otherScope" ? scope : bundle)
    var file = try #require(draft.document.file)
    if scenario == "incoming" {
      let incoming = file.configurations[0].groups[0].workflows.removeLast()
      file.configurations[0].groups.append(.init(
        id: "global",
        name: "Global",
        symbol: "",
        color: "",
        isEnabled: true,
        workflows: [incoming],
      ))
    }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "hide")
    #expect(try file.workflow(at: address).importedKeyboardRoute == nil)
    if scenario != "exact", scenario != "incoming" {
      #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["hide"] == nil)
      return
    }
    let preview = try file.previewOriginalKeyboardTrigger(at: address, layout: layout)
    #expect(preview.file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let document = try ConfigurationReader.parse(preview.file.encoded())
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: document).document
    let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["hide"])
    #expect(route.keys.count == 1 && route.allowedBundles == [bundle] && route.application?.action == .hide)
    try await verifyHide(approved, route: route, bundle: bundle, scenario: scenario)
  }

  private func verifyHide(
    _ approved: ConfigurationDocument, route: ConfigurationFile.ImportedKeyboardRoute, bundle: String, scenario: String,
  ) async throws {
    let app = RepeatTestApplication()
    app.bundle = bundle
    var effects = 0
    var secure = true
    let runner = ServiceRunner(frontmostApplication: { app }, secureInput: { secure }, recordAction: { action in
      guard case let .originalHide(saved) = action else { Issue.record("Unexpected action"); return }

      #expect(saved == route.application)
      effects += 1
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    #expect(try await runner.run("hide", origin: origin) == .noOp)
    #expect(try await runner.run("hide", origin: origin, matchedApplication: app) == .noOp)
    secure = false
    #expect(try await runner.run("hide", origin: origin, matchedApplication: RepeatTestApplication()) == .noOp)
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unpinned dispatch") },
      runMatchedMenu: { id, target in
        #expect(target == app)
        let outcome = try? await runner.run(id, origin: origin, matchedApplication: target)
        #expect(outcome == .succeeded)
      },
    )
    let incoming = route.guardedIncomingPaths?.first ?? []
    #expect(incoming.count == (scenario == "incoming" ? 2 : 0))
    for (index, key) in (incoming + route.keys).enumerated() {
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let consumed = tap.deliver(type: event.type, event: event) == nil
        if down || index < incoming.count { #expect(consumed == (index == incoming.count)) }
      }
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while effects == 0, ContinuousClock.now < deadline { await Task.yield() }
    #expect(effects == 1)
  }

  @Test func `scoped hide keeps its exact saved action and cannot open an absent application`() async throws {
    let front = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(front.bundleIdentifier)
    let command = open.replacingOccurrences(of: #""action":"open""#, with: #""action":"hide""#)
    let keys = #"{"key":"a","modifiers":["fn"]},{"key":"c"}"#
    let draft = try await imported([row("hide", keys, command: command)], bundle: bundle)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(draft.document.file?.approvedImportedKeyboardRoutes(layout: layout).isEmpty == true)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["hide"])
    let hide = try #require(route.application)
    #expect(hide.action == .hide && hide.modifiers.isEmpty && route.allowedBundles == [bundle])
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(route.keys[0].signature, isRepeat: false, bundle: "org.example.Other").match == .noMatch)
    #expect(session.keyDown(route.keys[0].signature, isRepeat: false, bundle: bundle).match == .partial)
    #expect(session.keyDown(route.keys[1].signature, isRepeat: false, bundle: bundle).match == .exact("hide"))
    let runner = ServiceRunner(frontmostApplication: { front }, recordAction: { action in
      guard case let .originalHide(saved) = action else { Issue.record("Unexpected action"); return }

      #expect(saved == hide)
    }, openEditor: { Issue.record("Unexpected launch") })
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    #expect(try await runner
      .run("hide", origin: .keyboardTrigger(processIdentifier: front.processIdentifier)) == .succeeded)
    #expect(!ServiceRunner.hideOriginal(hide, running: [], frontmost: front))
  }

  @Test func `approved saved focus keeps scope, mode conflicts and physical event semantics`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let kinds: [Command.WindowFocus.Kind] = [
      .moveFocusToPreviousWindowFront,
      .moveFocusToNextWindowGlobal,
      .moveFocusToNextWindow,
      .moveFocusToNextWindowCenter,
      .moveFocusToNextWindowUpperLeftQuarter,
    ]
    let source = focusSource(kinds, bundle: bundle)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == Set(kinds.map(\.rawValue)))
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    var calls: [ServiceWindowCommands.SavedFocus] = []
    var raised: [CGWindowID] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      runOriginalWindowFocus: { selection, source in
        #expect(source == app)
        calls.append(selection)
        guard case let .cycle(kind) = selection else { return true }

        return try Self.cycle(kind, raised: &raised)
      },
      openEditor: { Issue.record("Unexpected editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(draft.document)
    let origin = app.processIdentifier
    await #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
      try await runner.run(kinds[0].rawValue, origin: .keyboardTrigger(processIdentifier: origin))
    }
    runner.loadConfiguration(approved)
    try await verifyFocus(runner, kinds: kinds, origin: origin, session: &session, scope: (bundle, routes))
    let expected: [ServiceWindowCommands.SavedFocus] = [
      .cycle(.moveFocusToPreviousWindowFront), .cycle(.moveFocusToNextWindowGlobal), .cycle(.moveFocusToNextWindow),
      .center, .quarter(.topLeft),
    ]
    #expect(calls == expected + expected)
    #expect(raised == [3, 2, 4, 3, 2, 4])
  }

  private func focusSource(_ kinds: [Command.WindowFocus.Kind], bundle: String) -> String {
    let bindings = zip(kinds, ["g", "n", "s", "u", "c"]).map { kind, key in
      row(
        kind.rawValue,
        #"{"key":"\#(key)","modifiers":["fn"]}"#,
        command: #"""
        {"windowFocusCommand":{"kind":"\#(kind.rawValue)","meta":{"id":"step","name":"Focus","enabled":true}}}
        """#,
      )
    }
    let mode = #"{"id":"mode","name":"Test","isEnabled":true}"#
    let toggle = #"""
    {"id":"toggle","name":"Toggle","commands":[{"builtInCommand":{"kind":{"userMode":{"action":"toggle",\#
    "mode":\#(mode)}},"meta":{"id":"toggle","name":"Toggle","enabled":true}}}]}
    """#
    let blocked = bindings[0]
      .replacingOccurrences(of: #""id":"moveFocusToPreviousWindowFront""#, with: #""id":"blocked""#)
      .replacingOccurrences(of: #""key":"g""#, with: #""key":"x""#)
    return """
    [{"id":"c","name":"Config","userModes":[\(mode)],"groups":[
    {"id":"g","name":"Apps","rule":{"allowedBundleIdentifiers":["\(bundle)","org.example.Other"]},
     "workflows":[\(bindings.joined(separator: ",")),\(blocked)]},
    {"id":"m","name":"Conditional","userModes":[\(mode)],"workflows":\
    [\(blocked.replacingOccurrences(of: "\"id\":\"blocked\"", with: "\"id\":\"conditional\""))]},
    {"id":"toggle","name":"Modes","workflows":[\(toggle)]}]}]
    """
  }

  private static func cycle(_ kind: Command.WindowFocus.Kind, raised: inout [CGWindowID]) throws -> Bool {
    let rows = [(1, 10, 400), (4, 20, 400), (2, 20, 200), (3, 10, 400)].map { id, owner, width in
      WindowFocus.SpaceRing.Window(
        id: UInt32(id),
        owner: Int32(owner),
        frame: CGRect(x: 0, y: id, width: width, height: 300),
      )
    }
    let selected: CGWindowID?
    switch kind {
    case .moveFocusToPreviousWindowFront:
      return try WindowFeature.Operation.Cycle.run(
        .previous(nil), in: 10, isAppActive: { true },
        inventory: .init(
          focusedWindow: { 1 as CGWindowID },
          windows: { rows.map(\.id) }, candidates: { $0.map(Optional.some) },
          onScreenOwners: { Dictionary(uniqueKeysWithValues: rows.map { ($0.id, [$0.owner]) }) },
        ),
        raise: { raised.append($0) },
      ) != nil
    case .moveFocusToNextWindowGlobal:
      var ring = WindowFocus.SpaceRing()
      ring.update(rows)
      ring.observeFocus(windowID: 1, owner: 10)
      selected = ring.select(.next)?.id
    case .moveFocusToNextWindow:
      var ring = WindowFocus.StageRing()
      ring.observe(.init(windowID: 1, owner: 10), in: rows, scope: .stage)
      selected = ring.select(.next)
    default: return false
    }
    guard let id = selected else { return false }

    return try WindowFeature.Operation.RaiseVerifiedWindow.run(
      id: id,
      windows: { rows },
      identity: { $0.id },
      isCurrent: { true },
      raise: { raised.append($0.id) },
    ) == .raised
  }

  private func verifyFocus(
    _ runner: ServiceRunner, kinds: [Command.WindowFocus.Kind], origin: pid_t,
    session: inout KeyboardTriggers.OriginalKeyboardSession,
    scope: (String, [String: ConfigurationFile.ImportedKeyboardRoute]),
  ) async throws {
    let (bundle, routes) = scope
    for enabled in [false, true] {
      if enabled { #expect(try await runner.run("toggle") == .succeeded) }
      #expect(runner.legacyUserModes.enabledModes.isEmpty != enabled)
      for kind in kinds {
        let key = try #require(routes[kind.rawValue]?.keys.first?.signature)
        for allowed in [bundle, "org.example.Other"] {
          #expect(session.keyDown(key, isRepeat: false, bundle: allowed).match == .exact(kind.rawValue))
          #expect(session.keyDown(key, isRepeat: true, bundle: allowed).disposition == .suppress)
          session.keyUp()
          #expect(session.keyDown(key, isRepeat: false, bundle: "org.example.Unrelated").disposition == .passThrough)
        }
        #expect(try await runner.run(kind.rawValue, origin: .keyboardTrigger(processIdentifier: -1)) == .noOp)
        #expect(try await runner.run(kind.rawValue, origin: .keyboardTrigger(processIdentifier: origin)) == .succeeded)
      }
    }
  }
}
