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
  func `held Slash imports unless another sequence owns its continuation`(incoming: Bool) async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let browser = #"""
    "application":{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari",\#
    "path":"/Applications/Safari.app"},
    """#
    let destination = #"""
    {"openCommand":{\#(browser)"path":"https://example.invalid","meta":{"id":"open","name":"Open","enabled":true}}}
    """#
    let slash = #"{"key":"/"}"#
    let global = row("global", #"{"key":"l","modifiers":["fn"]},"# + slash, command: destination)
    let scoped = row(
      "held",
      slash + #",{"key":"j"}"#,
      command: destination,
      options: #""allowRepeat":false,"holdDuration":0.2,"#,
    )
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Global","workflows":[\#(incoming ? global : "")]},\#
    {"id":"s","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(scoped)]}]}]
    """#
    try Data(source.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft).document
    let file = try #require(approved.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    if incoming {
      #expect(routes["held"] == nil)
      let route = try #require(routes["global"])
      #expect(session.keyDown(route.keys[0].signature, isRepeat: false, bundle: scope, at: .zero).match == .partial)
      #expect(session.keyDown(route.keys[1].signature, isRepeat: false, bundle: scope, at: .milliseconds(10))
        .match == .exact("global"))
    } else {
      let route = try #require(routes["held"])
      let delay = try #require(route.prefixHoldMilliseconds)
      #expect(session.keyDown(route.keys[0].signature, isRepeat: false, bundle: scope, at: .zero).match == .partial)
      #expect(session.keyDown(route.keys[1].signature, isRepeat: false, bundle: scope, at: .milliseconds(delay + 1))
        .match == .exact("held"))
    }
  }

  @Test(arguments: [false, true])
  func `scoped menu pairs coexist with triples on the same root`(overlap: Bool) async throws {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":"Close"},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Close"}}]}}
    """#
    let root = #"{"key":"z","modifiers":["^"]}"#
    let leaf = #",{"key":"c","modifiers":["^"]}"#
    let middle = overlap ? leaf : #",{"key":"a","modifiers":["^"]}"#
    let draft = try await imported([
      row("pair", root + leaf, command: menu),
      row("triple", root + middle + leaf, command: menu),
    ])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let increment = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: increment.document).document
    let file = try #require(approved.file)
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    if overlap {
      #expect(routes.isEmpty)
      return
    }

    let pair = try #require(routes["pair"])
    let triple = try #require(routes["triple"])
    var matcher = KeyboardActivation.MatchingSession(rules: rules)
    func stroke(
      _ key: ConfigurationFile.ImportedKeyboardRoute.Key, bundle: String? = nil,
    ) -> KeyboardTriggers.Decision {
      matcher.decide(key.signature, at: .zero, pid: 1, bundleID: bundle ?? scope)
    }
    #expect(stroke(pair.keys[0], bundle: "org.example.Other").match == .noMatch)
    #expect(stroke(pair.keys[0]).match == .partial)
    #expect(stroke(pair.keys[1]).match == .exact("pair"))
    #expect(stroke(triple.keys[0]).match == .partial)
    #expect(stroke(triple.keys[1]).match == .partial)
    #expect(stroke(triple.keys[2]).match == .exact("triple"))
  }

  @Test(arguments: [false, true], [false, true])
  func `held Slash imports only where a reviewed shared prefix reserves Slash`(
    keepPartial: Bool,
    generated: Bool,
  ) async throws {
    let app = try #require(NSWorkspace.shared
      .runningApplications
      .first { $0.activationPolicy == .regular && $0.bundleIdentifier != nil })
    let scope = try #require(app.bundleIdentifier)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let (candidate, layout) = try await heldSlashFile(
      scope: scope,
      directory: directory,
      keepPartial: keepPartial,
      generated: generated,
    )
    let approval = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(candidate)))
    var file = try #require(approval.document.file)
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    if generated, !keepPartial {
      #expect(routes["held"] == nil)
      return
    }
    let route = try #require(routes["held"])
    let key = try verifySlashRoute(routes: routes, route: route, rules: rules, scope: scope, generated: generated)
    var standalone = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(standalone.keyDown(key, isRepeat: false, bundle: "org.example.Other", at: .zero).match == .noMatch)
    #expect(standalone.keyDown(key, isRepeat: false, bundle: scope, at: .zero).match == .partial)
    let delay = try #require(route.prefixHoldMilliseconds)
    let leaf = route.keys[1].signature
    #expect(standalone.keyDown(leaf, isRepeat: false, bundle: scope, at: .milliseconds(delay + 1))
      .match == .exact("held"))
    _ = standalone.keyUp(leaf, at: .milliseconds(delay + 2))
    #expect(standalone.keyDown(leaf, isRepeat: false, bundle: scope, at: .milliseconds(delay + 3))
      .match == .exact("held"))
    if generated {
      _ = standalone.keyUp(leaf, at: .milliseconds(delay + 3))
      #expect(standalone.keyDown(leaf, isRepeat: false, bundle: scope, at: .milliseconds(delay + 4))
        .match == .exact("held"))
      try await verifySlashOutput(app: app, route: route, document: approval.document)
    }
    _ = standalone.keyUp(key, at: .milliseconds(delay + 4))
    #expect(standalone.keyDown(leaf, isRepeat: false, bundle: scope, at: .milliseconds(delay + 5)).match == .noMatch)

    file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = nil
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["held"] == nil)
  }

  @Test(arguments: [false, true])
  func `only the last exact global menu claimant can run`(unsupportedWinner: Bool) async throws {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Close","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Close"}}]}}
    """#
    let keys = #"{"key":"m","modifiers":["$","~","@"]}"#
    let draft = try await imported([
      row("earlier", keys, command: menu),
      row("later", keys, command: menu, options: unsupportedWinner ? #""passthrough":true,"# : ""),
    ])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let increment = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      $0.configurations[0].groups[0].rule = nil
      for index in $0.configurations[0].groups[0].workflows.indices {
        $0.configurations[0].groups[0].workflows[index].importedKeyboardRoute = nil
      }
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: increment.document).document
    let file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    try #require(Set(routes.keys) == (unsupportedWinner ? [] : ["later"]))
    if unsupportedWinner { return }

    let route = try #require(routes["later"])
    #expect(route.allowedBundles.isEmpty && route.excludedBundleIdentifiers == nil)
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    let chord = route.keys[0].signature
    #expect(session.keyDown(chord, isRepeat: false, bundle: scope).match == .exact("later"))
    #expect(session.keyDown(chord, isRepeat: true, bundle: scope).match != .exact("later"))
  }

  @Test(arguments: [false, true], [false, true])
  func `a workspace chord only reserves exact actions with its required modifiers`(
    includesFn: Bool,
    staticText: Bool,
  ) async throws {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":"Continue"},\#
    "tokens":[{"menuItem":{"name":"Debug"}},{"menuItem":{"name":"Continue"}}]}}
    """#
    let text = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"staticText","compare":{"equals":{}},"properties":["value"],\#
    "value":"Fixture"}],"meta":{"id":"click","enabled":true,"name":"Click"}}}
    """#
    let workspace = #"""
    {"bundledCommand":{"kind":{"workspace":{"command":{"id":"workspace","applications":[],\#
    "appToggleModifiers":["r$"],"hideOtherApps":false}}},"meta":{"id":"workspace-command","name":"Workspace",\#
    "enabled":true}}}
    """#
    let workspaceKeys = #"{"key":"4","modifiers":["fn"]}"#
    let menuKeys = includesFn ? #"{"key":"4","modifiers":["r$","fn"]}"# : #"{"key":"4","modifiers":["r$","r@"]}"#
    let draft = try await imported([
      row("workspace", workspaceKeys, command: workspace),
      row("earlier", menuKeys, command: menu),
      row("winner", menuKeys, command: staticText ? text : menu),
    ])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let edit = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: edit.document).document
    let file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    try #require(Set(routes.keys) == (includesFn ? [] : ["winner"]))
    if includesFn { return }

    let signature = try #require(routes["winner"]?.keys.first?.signature)
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(signature, isRepeat: false, bundle: "org.example.Other").match == .noMatch)
    #expect(session.keyDown(signature, isRepeat: false, bundle: scope).match == .exact("winner"))
  }

  @Test func `menu chord is withheld when it also completes a global sequence`() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let browser = #"""
    "application":{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari",\#
    "path":"/Applications/Safari.app"},
    """#
    let destination = #"""
    {"openCommand":{\#(browser)"path":"https://example.invalid","meta":{"id":"open","name":"Open","enabled":true}}}
    """#
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Close","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Close"}}]}}
    """#
    let leaf = #"{"key":"j"}"#
    let global = row("web", #"{"key":"l","modifiers":["fn"]},"# + leaf, command: destination)
    let scoped = row("menu", leaf, command: menu)
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Websites","workflows":[\#(global)]},{"id":"s",\#
    "name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(scoped)]}]}]
    """#
    try Data(source.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    let approval = try await ConfigurationWriter.prepareActivationApproval(in: draft)
    let file = try #require(approval.document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["menu"] == nil)
    let web = try #require(routes["web"])
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(web.keys[1].signature, isRepeat: false, bundle: scope).match == .noMatch)
    session.keyUp()
    #expect(session.keyDown(web.keys[0].signature, isRepeat: false, bundle: scope).match == .partial)
    #expect(session.keyDown(web.keys[1].signature, isRepeat: false, bundle: scope).match == .exact("web"))
  }

  private func heldSlashFile(
    scope: String,
    directory: URL,
    keepPartial: Bool,
    generated: Bool,
  ) async throws -> (ConfigurationFile, KeyCodeSystem.Layout.ShortcutLookup) {
    let folder = #"{"openCommand":{"path":"\#(directory.path)","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    let url = #"{"openCommand":{"path":"https://example.invalid","meta":{"id":"url","name":"Open","enabled":true}}}"#
    let slash = #"{"key":"/"}"#
    let sibling = row("folder", space + #",{"key":"f"},{"key":"a"}"#, command: folder)
    let blocked = row("blocked", space + "," + slash + #",{"key":"a"}"#, command: #"{"futureCommand":{}}"#)
    let options = #""allowRepeat":false,"holdDuration":0.2,"# + (keepPartial ? #""keepLastPartialMatch":true,"# : "")
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"t","modifiers":["$",\#
    "@"]}]}}},"meta":{"id":"send","name":"Send","enabled":true}}}
    """#
    let held = row("held", slash + #",{"key":"j"}"#, command: generated ? output : url, options: options)
    let excluded = generated ? "," + row("local", space + #",{"key":"d"}"#, command: #"{"futureCommand":{}}"#) : ""
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Global","workflows":[\#(sibling),\#(blocked)]},{"id":"s",\#
    "name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(held)\#(excluded)]}]}]
    """#
    let path = directory.appending(path: "source.json")
    try Data(source.utf8).write(to: path)
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: path).document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["held"] == nil)
    try file.importOriginalKeyboardTriggers(in: "s", layout: layout)
    let before = file
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    // Reviewing the owner must not silently opt in a previously blocked sibling group.
    #expect(file.configurations[0].groups[1].workflows[0].importedKeyboardRoute == nil)
    let groups = await file.newlyAvailableKeyboardGroups(since: before, layout: layout)
    #expect(groups.triggers == (generated && !keepPartial ? [] : ["Scoped"]))
    #expect(groups.scripts.isEmpty)
    try file.importOriginalKeyboardTriggers(in: "s", layout: layout)
    #expect(await file.newlyAvailableKeyboardGroups(since: before, layout: layout).triggers.isEmpty)
    return (file, layout)
  }

  private func verifySlashReservation(
    rules: [KeyboardTriggers.Rule],
    preceding: ConfigurationFile.ImportedKeyboardRoute.Key,
    key: KeyboardTriggers.Signature,
    scope: String,
    generated: Bool,
  ) {
    let shared = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    #expect(shared.reservesContinuation(
      preceding.signature,
      followedBy: key,
      bundle: scope,
      canRunWorkflow: { $0 == "folder" },
    ) == !generated)
    #expect(!shared.reservesContinuation(
      preceding.signature,
      followedBy: key,
      bundle: scope,
      canRunWorkflow: { _ in false },
    ))
  }

  private func verifySlashOutput(
    app: NSRunningApplication,
    route: ConfigurationFile.ImportedKeyboardRoute,
    document: ConfigurationDocument,
  ) async throws {
    var calls = 0
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        guard case let .keyboardSequence(sequence) = action else { Issue.record("Unexpected action"); return }

        #expect(sequence == route.generatedKeyboardSequence)
        calls += 1
      },
      openEditor: { Issue.record("Unexpected editor") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    #expect(try await runner
      .run("held", origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
    #expect(calls == 1)
  }

  private func verifySlashRoute(
    routes: [String: ConfigurationFile.ImportedKeyboardRoute], route: ConfigurationFile.ImportedKeyboardRoute,
    rules: [KeyboardTriggers.Rule], scope: String, generated: Bool,
  ) throws -> KeyboardTriggers.Signature {
    if generated {
      #expect(route.generatedKeyboardSequence?.layoutPlayback?.keys == [.init(
        label: "t",
        modifiers: [.shift, .command],
      )])
    }
    let preceding = try #require(generated ? route.guardedPrecedingKeys?.first : route.requiredSharedPrecedingKey)
    #expect(preceding == routes["folder"]?.keys.first)
    let key = route.keys[0].signature
    verifySlashReservation(
      rules: rules,
      preceding: preceding,
      key: key,
      scope: scope,
      generated: generated,
    )
    return key
  }
}
