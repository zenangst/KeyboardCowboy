import AppKit
import Configuration
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import ServiceIPC
import Testing

private enum NewWindowScenario: CaseIterable {
  case unique, noNew, multipleNew, existingFocus, lostFocus, disappeared, relaunched, unknownIdentity, dispatchFailed,
       tileRejected, staleRevision
}

@MainActor private func windowSnapshots(
  _ scenario: NewWindowScenario,
) -> (WindowTilingNewWindow.Snapshot, [WindowTilingNewWindow.Snapshot]) {
  let launch = Date(timeIntervalSince1970: 1)
  func snapshot(
    _ ids: Set<CGWindowID>,
    _ focused: CGWindowID,
    launchDate: Date? = Date(timeIntervalSince1970: 1),
  ) -> WindowTilingNewWindow.Snapshot {
    .init(pid: 1, launchDate: launchDate, windows: ids, focused: focused)
  }
  let before = snapshot([10, 11], 10, launchDate: scenario == .unknownIdentity ? nil : launch)
  let old = snapshot([10, 11], 10), new = snapshot([10, 11, 12], 12)
  let snapshots: [WindowTilingNewWindow.Snapshot] = switch scenario {
  case .unique, .tileRejected, .staleRevision: [old, new, new]
  case .noNew: [old, old, old]
  case .multipleNew: [snapshot([10, 11, 12, 13], 12), new, new]
  case .existingFocus: [snapshot([10, 11], 11), old, old]
  case .lostFocus: [new, snapshot([10, 11, 12], 11)]
  case .disappeared: [new, old]
  case .relaunched: [snapshot([10, 11, 12], 12, launchDate: launch + 1)]
  case .unknownIdentity, .dispatchFailed: []
  }
  return (before, snapshots)
}

@Test(arguments: NewWindowScenario.allCases)
@MainActor private func `new window handoff`(_ scenario: NewWindowScenario) async throws {
  let (before, snapshots) = windowSnapshots(scenario)
  var reads = snapshots.makeIterator()
  var effects: [String] = []
  var current = true
  let result = try await WindowTilingNewWindow.openAndTile(before: before, isCurrent: { current }, dispatch: {
    effects.append("open")
    return scenario != .dispatchFailed
  }, read: {
    if scenario == .staleRevision { current = false }
    return reads.next()
  }, interval: .zero, attempts: 3, tile: { id in
    effects.append("tile \(id)")
    return scenario != .tileRejected
  })
  #expect(result == (scenario == .unique))
  let expected: [String] = switch scenario {
  case .unique, .tileRejected: ["open", "tile 12"]
  case .unknownIdentity: []
  default: ["open"]
  }
  #expect(effects == expected)
}

private enum SettingsScenario: CaseIterable {
  case success, menuMiss, existing, multiple, relaunched, unrelatedPanel, reusedID, wrongPane
  case duplicateChoice, unconfirmed, otherChoice, lostFocus, sheet, stale, wrongCloseOwner, closeRejected, stillOpen
}

/// The owner token is fixture truth. A CG window delta and matching labels cannot supply it.
@Test(arguments: SettingsScenario.allCases, ["light", "dark"])
@MainActor private func `Settings handoff requires independent ownership and confirmed selection`(
  _ scenario: SettingsScenario,
  choice: String,
) async throws {
  let launch = Date(timeIntervalSince1970: 1)
  let before = WindowTilingNewWindow.Snapshot(pid: 1, launchDate: launch, windows: [10], focused: 10)
  let opened = WindowTilingNewWindow.Snapshot(
    pid: 1, launchDate: scenario == .relaunched ? launch + 1 : launch,
    windows: scenario == .existing ? [10] : scenario == .multiple ? [10, 11, 12] : [10, 11],
    focused: scenario == .existing ? 10 : 11,
  )
  var effects: [String] = []
  var reachedNewWindow = false
  let settingsOwner: CGWindowID = scenario == .unrelatedPanel ? 12 : 11
  let pane = scenario == .wrongPane ? "Other" : "General"
  let choices = scenario == .duplicateChoice ? [choice, choice] : ["light", "dark"]
  let selected = scenario == .unconfirmed ? [] : scenario == .otherChoice ? ["other"] : [choice]
  let focused = scenario == .lostFocus ? before.focused : opened.focused
  let closeOwner = scenario == .wrongCloseOwner ? before.focused : opened.focused
  let initialElement = UUID()
  let finalElement = scenario == .reusedID ? UUID() : initialElement
  let sheets = scenario == .sheet ? [13] : []
  let revision = 1
  let finalRevision = scenario == .stale ? 2 : revision
  let remaining = scenario == .stillOpen ? opened.windows : before.windows
  let completed = try await WindowTilingNewWindow.openAndTile(
    before: before, dispatch: { scenario != .menuMiss }, read: { opened }, interval: .zero, attempts: 1,
    tile: { id in
      reachedNewWindow = true
      guard id == settingsOwner else { return false }

      effects.append("General")
      guard pane == "General", choices.filter({ $0 == choice }).count == 1 else { return false }

      effects.append(choice)
      guard selected == [choice], focused == id, closeOwner == id, sheets.isEmpty,
            finalRevision == revision, finalElement == initialElement else { return false }

      effects.append("close \(id)")
      guard scenario != .closeRejected else { return false }

      return remaining == before.windows
    },
  )
  let expected: [String] = switch scenario {
  case .menuMiss, .existing, .multiple, .relaunched, .unrelatedPanel: []
  case .wrongPane, .duplicateChoice: ["General"]
  case .success, .closeRejected, .stillOpen: ["General", choice, "close 11"]
  default: ["General", choice]
  }
  #expect(effects == expected)
  #expect(completed == (scenario == .success))
  if scenario == .unrelatedPanel { #expect(reachedNewWindow) }
}

@Test(arguments: ["none", "protected", "unsupported"])
@MainActor func `reviewed new window pair ignores protected incoming path`(incoming: String) async throws {
  let (app, source) = try makeWindowTilingNewWindowAppSource(incoming: incoming)
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  try Data(source.utf8).write(to: url)
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let edit = try await ConfigurationWriter.prepareEdit(in: draft) {
    try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
  }
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: edit.document).document
  let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout)
  if incoming == "unsupported" {
    #expect(routes["new"] == nil)
    return
  }
  let route = try #require(routes["new"])
  #expect(route.newWindowTiling == .top && route.claimsSharedPrefix == true)
  #expect((route.newWindowIncomingPath != nil) == (incoming == "protected"))

  var effects: [String] = []
  let runner = newWindowRunner(app: app, route: route, record: { effects.append($0) })
  defer { runner.stop() }
  runner.loadConfiguration(approved)
  try await verifyWindowPair(app: app, runner: runner, approved: approved, route: route, effects: { effects })
}

@MainActor private func newWindowRunner(
  app: NSRunningApplication, route: ConfigurationFile.ImportedKeyboardRoute, record: @escaping (String) -> Void,
) -> ServiceRunner {
  ServiceRunner(
    frontmostApplication: { app },
    hasAccessibility: { true },
    canPost: { true },
    runNewWindowTiling: { sequence, kind, target, _ in
      #expect(target == app && kind == .top && sequence == route.generatedKeyboardSequence)
      let launch = Date(timeIntervalSince1970: 1)
      let before = WindowTilingNewWindow.Snapshot(pid: 1, launchDate: launch, windows: [10], focused: 10)
      let after = WindowTilingNewWindow.Snapshot(pid: 1, launchDate: launch, windows: [10, 11], focused: 11)
      return try await WindowTilingNewWindow.openAndTile(before: before, dispatch: {
        record("open")
        return true
      }, read: { after }, interval: .zero, tile: { id in
        record("tile \(id)")
        return true
      })
    },
    openEditor: {},
  )
}

@MainActor private func verifyWindowPair(
  app: NSRunningApplication, runner: ServiceRunner, approved: ConfigurationDocument,
  route: ConfigurationFile.ImportedKeyboardRoute, effects: () -> [String],
) async throws {
  var result: ServiceIPC.RunOutcome?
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
  keyboard.replace(
    from: approved,
    activeModeID: nil,
    pressPeek: { _, _ in nil },
    releasePeek: { _, _ in },
    run: { id, pid in
      do { result = try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) } catch {
        Issue.record(error)
      }
    },
  )
  let context = try #require(tap)
  func press(_ key: ConfigurationFile.ImportedKeyboardRoute.Key) throws -> Bool {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = CGEventFlags(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(app.processIdentifier))
    let suppressed = context.deliver(type: .keyDown, event: event) == nil
    event.type = .keyUp
    #expect((context.deliver(type: .keyUp, event: event) == nil) == suppressed)
    return suppressed
  }
  if let path = route.newWindowIncomingPath {
    for key in path { #expect(try !press(key)) }
    #expect(try !press(route.keys[1]))
    #expect(result == nil && effects().isEmpty)
  }
  for key in route.keys { #expect(try press(key)) }
  let deadline = ContinuousClock.now + .seconds(1)
  while result == nil, ContinuousClock.now < deadline { await Task.yield() }
  #expect(result == .succeeded)
  #expect(effects() == ["open", "tile 11"])
}

@MainActor private func makeWindowTilingNewWindowAppSource(
  incoming: String,
) throws -> (NSRunningApplication, String) {
  let app = try #require(NSWorkspace.shared.frontmostApplication)
  let bundle = try #require(app.bundleIdentifier)
  let extra = incoming == "unsupported" ? #""passthrough":true,"# : ""
  let other = incoming == "none" ? "" : #"""
  ,{"id":"incoming","name":"Incoming","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},\#
  "workflows":[{"id":"ancestor","name":"Existing","commands":[{"futureCommand":{}}],
     "trigger":{"keyboardShortcuts":{\#(extra)"holdDuration":0.05,"shortcuts":[{"key":"Space","modifiers":["fn"]},\#
  {"key":"/","modifiers":["fn"]},{"key":"w","modifiers":["fn"]}]}}}]}
  """#
  let source = #"""
  [{"id":"c","name":"Config","groups":[{"id":"g","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},\#
  "workflows":[
    {"id":"new","name":"New Window Top","execution":"serial","commands":[
      {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"n","modifiers":["$",\#
  "@"]}]}}},"meta":{"id":"open","name":"Open","enabled":true}}},
      {"windowTilingCommand":{"kind":"top","meta":{"id":"top","name":"Tile","enabled":true}}}
    ],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"w","modifiers":["fn"]},{"key":"k","modifiers":["fn"]}]}}},
    {"id":"sibling","name":"Reserved","commands":[{"futureCommand":{}}],
      "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"w","modifiers":["fn"]},{"key":"l","modifiers":["fn"]}]}}}
  ]},{"id":"global","name":"Global","workflows":[
    {"id":"repeat-root","name":"Reserved","commands":[{"futureCommand":{}}],
      "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"w","modifiers":["fn"]},{"key":"w","modifiers":["fn"]}]}}}
  ]},{"id":"terminals","name":"Terminals","rule":{"allowedBundleIdentifiers":["org.example.TerminalOne",\#
  "org.example.TerminalTwo"]},"workflows":[
    {"id":"terminal","name":"Reserved","commands":[{"futureCommand":{}}],
      "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"w","modifiers":["fn"]},{"key":"q","modifiers":["fn"]}]}}}
  ]}\#(other)]}]
  """#
  return (app, source)
}
