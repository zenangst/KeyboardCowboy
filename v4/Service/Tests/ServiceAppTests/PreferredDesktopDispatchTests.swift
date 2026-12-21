import AppKit
import Carbon
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct PreferredDesktopDispatchTests {
  private func tabChord(
    _ key: KeyboardTriggers.Signature,
    rule: SystemFunctionInput.Rule,
    session: KeyboardTriggers.OriginalKeyboardSession,
    bundle: String?,
    routes: [String: ConfigurationFile.ImportedKeyboardRoute],
  ) throws -> String {
    var function = SystemFunctionInput(), matcher = session, replacements = KeyboardActivation.OriginalRebinding()
    function.rule = rule
    replacements.replace(with: routes)
    let router = MachPortSystem.EventRouter(syntheticSignature: KeyboardActivation.syntheticSignature)
    var matches: [String] = []
    let flags = CGEventFlags(rawValue: key.flags).subtracting(.maskSecondaryFn)
    func edge(_ code: UInt16, down: Bool, repeating: Bool = false) throws -> CGEvent? {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down))
      event.flags = flags
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      return router.route(event, type: event.type) { input in
        var forwards = true
        let pass = KeyboardActivation.route(input, remap: { raw in
          do { return try function.route(raw, eligible: true, emit: { _, _, _, _ in
          }) ?? true } catch { Issue.record(error); return false }
        }, afterRemap: { raw in
          if case .unhandled = replacements.receive(raw, bundle: bundle, secure: false, mayBegin: true) { return nil }
          Issue.record("A replacement intercepted a preferred desktop chord")
          return false
        }, match: { raw in
          guard let signature = KeyboardTriggers.Signature(
            eventKeyCode: raw.logicalKeyCode,
            flags: raw.event.flags.rawValue,
          ) else { return }

          let decision = matcher.keyDown(signature, isRepeat: raw.isRepeat, bundle: bundle)
          if case let .exact(id) = decision.match { matches.append(id) }
          do {
            forwards = try function.finishMatch(
              raw,
              forwards: decision.disposition == .passThrough,
              emit: { _, _, _, _ in },
            )
          } catch { Issue.record(error) }
        })
        return pass && forwards ? .passThrough : .suppress
      }
    }
    let tab = UInt16(kVK_Tab)
    #expect(try edge(tab, down: true) == nil)
    #expect(try edge(key.keyCode, down: true) == nil)
    #expect(try edge(key.keyCode, down: true, repeating: true) == nil)
    #expect(try edge(key.keyCode, down: false) == nil)
    _ = try edge(tab, down: false)
    #expect(!function.awaitsRelease && matches.count == 1)
    return try #require(matches.first)
  }

  private func desktopCommand() throws -> ConfigurationDocument.CommandRow {
    let row = #"""
    {"id":"step","name":"Desktop","content":{"navigation":{"_0":{"desktop":{"_0":2}},"metadata":{"id":"step",\#
    "name":"Desktop","enabled":true}}}}
    """#
    return try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(row.utf8))
  }

  @Test(arguments: [false, true])
  func `scoped actions precede preferred globals after review`(globalFirst: Bool) async throws {
    let fixture = LegacyKeyboardMigrationTests()
    let chord = #"{"key":"g","modifiers":["fn"]}"#
    let cycle = #"""
    {"windowFocusCommand":{"kind":"moveFocusToNextWindowFront","meta":{"id":"step","name":"Cycle","enabled":true}}}
    """#
    let local = try await fixture.imported([fixture.row("cycle", chord, command: cycle)])
    let global = try await fixture.imported([fixture.row("switch", chord)], groupID: "desktop")
    var file = try #require(local.document.file)
    var group = try #require(global.document.file?.configurations[0].groups.first)
    group.rule = nil
    group.workflows[0].commands = try [desktopCommand()]
    file.configurations[0].groups.insert(group, at: globalFirst ? 0 : 1)
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["desktop"]
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    await file.migrateLegacyKeyboardTriggers()
    let index = globalFirst ? 1 : 0
    file.configurations[0].groups[index].workflows[0].importedKeyboardRoute = nil
    file.requiresActivationReview = false
    let before = file.approvedImportedKeyboardRoutes(layout: layout)
    try #require(Set(before.keys) == ["switch"])
    let preview = try file.previewOriginalKeyboardTrigger(
      at: .init(configurationID: "c", groupID: "g", workflowID: "cycle"), layout: layout,
    )
    #expect(preview.newShellProposals.isEmpty)
    #expect(preview.file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(
      preview.file.encoded(),
    ))
    .document
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["switch"] == before["switch"])
    let key = try #require(routes["cycle"]?.keys.first?.signature)
    let session = try #require(KeyboardActivation.importedSession(routes: routes))
    for (bundle, expected) in [(fixture.scope, "cycle"), ("org.example.Other", "switch")] {
      #expect(try tabChord(key, rule: .init(), session: session, bundle: bundle, routes: routes) == expected)
    }
  }

  @Test func `preferred desktop action dispatches once after Tab remapping`() async throws {
    let source = #"""
    [{"id":"config","name":"Example","groups":[{"id":"desktop","name":"Desktop","workflows":[{
      "id":"switch","name":"Switch","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["fn"]}]}},
      "commands":[{"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.finder",
      "bundleName":"Finder","displayName":"Finder","path":"/System/Library/CoreServices/Finder.app"},
      "meta":{"enabled":true,"id":"step","name":"Open"}}}]}]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].workflows[0].commands = try [desktopCommand()]
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["desktop"]
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    var active = try #require(approved.file)
    let routes = active.approvedImportedKeyboardRoutes(layout: layout)
    let key = try #require(routes["switch"]?.keys.first?.signature)
    let session = try #require(KeyboardActivation.importedSession(file: active, layout: layout))
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let winner = try tabChord(key, rule: .init(), session: session, bundle: app.bundleIdentifier, routes: routes)
    var desktops: [Int] = []
    let runner = ServiceRunner(hasAccessibility: { true }, canPost: { true }, recordAction: { action in
      if case let .space(.desktop(number)) = action { desktops.append(number) }
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    #expect(try await runner
      .run(winner, origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
    #expect(desktops == [2])
    active.configurations[0].preferredImportedKeyboardGroupIDs = ["desktop", "unknown"]
    #expect(active.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  }

  @Test(arguments: [false, true])
  func `a reviewed workflow with disabled siblings sends its configured shortcut once`(scoped: Bool) async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let source = disabledSiblingSource(scoped: scoped, bundle: bundle)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(draft.document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let workflow = file.configurations[0].groups[0].workflows[0]
    try file.importOriginalKeyboardTriggers(in: "group", layout: layout)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let marker = file.configurations[0].groups[0].workflows[0].importedKeyboardRoute
    if scoped {
      let marker = try #require(marker)
      #expect(marker.allowedBundles == [bundle])
    } else {
      #expect(marker == nil)
      // Global taps require an exact prior review.
      let sourceCode = try #require(layout.keyCode(for: "d"))
      let trigger = ConfigurationFile.ImportedKeyboardRoute.Key(
        display: "fn d",
        code: UInt16(sourceCode),
        flags: CGEventFlags([
          .maskNonCoalesced,
          .maskSecondaryFn,
        ]).rawValue,
      )
      let output = try #require(workflow.originalKeyTap(layout: layout))
      file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = .init(
        keys: [trigger],
        bundleIdentifier: nil,
        keyTap: output,
      )
    }
    let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
    try await verifyPreferredDesktopDispatch(
      app: app,
      bundle: bundle,
      layout: layout,
      workflow: workflow,
      pending: pending,
    )
  }

  private func verifyPreferredDesktopDispatch(
    app: NSRunningApplication,
    bundle: String,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    workflow _: ConfigurationDocument.Workflow,
    pending: ConfigurationDocument,
  ) async throws {
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let active = try #require(approved.file)
    let routes = active.approvedImportedKeyboardRoutes(layout: layout)
    let key = try #require(routes["tap"]?.keys.first?.signature)
    let session = try #require(KeyboardActivation.importedSession(file: active, layout: layout))
    let winner = try tabChord(key, rule: .init(), session: session, bundle: bundle, routes: routes)
    var taps: [ConfigurationFile.ImportedKeyboardRoute.Key] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        if case let .originalKeyTap(key) = action {
          taps.append(key)
        } else { Issue.record("Unexpected workflow action") }
      },
      openEditor: {},
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    #expect(try await runner
      .run(winner, origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
    #expect(taps.count == 1 && taps[0].code == kVK_Space && CGEventFlags(rawValue: taps[0].flags)
      .contains(.maskCommand))
    #expect(runner.originalRoutes?.routes[winner]?.keyTap == taps.first)
    runner.loadConfiguration(pending)
    #expect(runner.originalRoutes == nil)
    await #expect(throws: ServiceIPC.Failure.self) {
      try await runner.run(winner, origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
    }
    #expect(taps.count == 1)
  }

  private func disabledSiblingSource(
    scoped: Bool,
    bundle: String,
  ) -> String {
    let rule = scoped ? #""rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"# : ""
    return #"""
    [{"id":"config","name":"Example","groups":[{"id":"group","name":"Keys",\#(rule)"workflows":[{
      "id":"tap","name":"Send shortcut","trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"d",\#
    "modifiers":["fn"]}]}},
      "commands":[{"scriptCommand":{"kind":{"shellScript":{}},"meta":{"enabled":false,"id":"unused","name":"Unused"},
      "source":{"inline":{"_0":"echo unused"}}}},{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,
      "keyboardShortcuts":[{"key":"Space","modifiers":["@"]}]}}},"meta":{"id":"send","enabled":true,"name":"",\#
    "delay":50}}}]}]}]}]
    """#
  }
}
