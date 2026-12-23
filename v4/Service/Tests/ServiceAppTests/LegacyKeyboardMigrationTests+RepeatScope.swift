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
  @Test func `retired stage modifier migrates without bypassing original shortcut review`() async throws {
    let staged = open.replacingOccurrences(
      of: #""action":"open""#,
      with: #""action":"open","modifiers":["addToStage"]"#,
    )
    let draft = try await imported([
      row("staged", #"{"key":"g","modifiers":["@"]}"#, command: staged),
      row("ordinary", #"{"key":"d","modifiers":["@"]}"#),
    ])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(draft.document.file?.approvedImportedKeyboardRoutes(layout: layout).isEmpty == true)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let workflows = file.configurations.flatMap(\.groups).flatMap(\.workflows)
    let original = try #require(workflows.first { $0.id == "staged" }?.commands.first)
    #expect(original.legacyPayload == nil && original.editableOpenAppCommand?.modifiers.isEmpty == true)
    #expect(Set(file.approvedImportedKeyboardRoutes(layout: layout).keys) == ["ordinary", "staged"])
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    let key = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["staged"]?.keys.first)
    #expect(session.keyDown(key.signature, isRepeat: false, bundle: scope).match == .exact("staged"))
  }

  @Test func `unsupported or conflicting branch blocks its entire prefix but not unrelated roots`() async throws {
    let branch = space + #",{"key":"d"}"#
    let good = row("valid", branch)
    let independent = row("single", #"{"key":"g","modifiers":["@"]}"#)
    for blocked in [
      row("same", space + #",{"key":"D"}"#), row("terminal", space),
      row("longer", branch + #",{"key":"f"}"#),
      row("hold", space + #",{"key":"h"}"#, options: #""holdDuration":0.3,"#),
      row("leader", space + #",{"key":"h"}"#, options: #""leaderKey":true,"#),
      row("pass", space + #",{"key":"h"}"#, options: #""passthrough":true,"#),
      row("missing", space + #",{"key":"unknown-label"}"#),
      row(
        "script",
        space + #",{"key":"s"}"#,
        command: #"""
        {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"echo fixture"}},"meta":{"id":"s",\#
        "name":"Script","enabled":true}}}
        """#,
      ),
    ] {
      let draft = try await imported([good, blocked, independent])
      let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
      let file = try #require(approved.file)
      let routes = try file.approvedImportedKeyboardRoutes(layout: .current())
      #expect(Set(routes.keys) == ["single"])
      #expect(file.activationReview().legacyTriggerWorkflows.count == 2)
    }
  }

  @Test(arguments: ["hide", "close"])
  func `disabled original application workflows stay unbound after review`(action: String) async throws {
    let command = open.replacingOccurrences(of: #""action":"open""#, with: #""action":"\#(action)""#)
    let disabled = row("disabled", space, command: command)
      .replacingOccurrences(of: #""id":"disabled""#, with: #""id":"disabled","enabled":false"#)
    let draft = try await imported([disabled])
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let workflow = try #require(file.configurations.first?.groups.first?.workflows.first)
    #expect(!workflow.isEnabled && workflow.importedKeyboardRoute == nil)
    #expect(try KeyboardActivation.importedSession(file: file, layout: .current()) == nil)
  }

  @Test(arguments: ["menu", "focus", "resize", "playback"])
  func `repeat rechecks the saved destination scope against fresh focus`(kind: String) async throws {
    let file = try await reviewRepeatTarget(kind: kind)
    let app = RepeatTestApplication()
    let other = RepeatTestApplication()
    other.bundle = "com.example.Other"
    var current: NSRunningApplication = app
    var effects: [String] = []
    var window: CGWindowID = 0
    var canPost = true
    var duringLookup: () -> Void = {}
    let runner = ServiceRunner(
      frontmostApplication: { current },
      hasAccessibility: { true },
      canPost: { canPost },
      focusedButtonWindow: { target in
        duringLookup()
        return WindowFocusTarget(id: window, pid: target.processIdentifier, launchDate: target.launchDate)
      }, secureInput: { false }, recordAction: { action in
        recordRepeat(action: action, file: file, effects: &effects)
      },
      openEditor: {},
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    let origin = try await verifyInitialRepeat(app: app, runner: runner, kind: kind)
    current = other
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("repeat", origin: .keyboardTrigger(processIdentifier: other.processIdentifier))
    }
    current = app
    if kind == "resize" {
      #expect(try await runner.run("repeat", origin: origin) == .noOp)
      window = 43
      duringLookup = { current = other }
      #expect(try await runner.run("repeat", origin: origin) == .noOp)
      current = app
      duringLookup = { [weak runner] in runner?.configurationReloadFailed = true }
      #expect(try await runner.run("repeat", origin: origin) == .noOp)
      runner.configurationReloadFailed = false
      duringLookup = {}
    }
    if kind == "playback" {
      canPost = false
      await #expect(throws: ServiceIPC.Failure.accessibilityRequired) { try await runner.run("repeat", origin: origin) }
      canPost = true
    }
    #expect(try await runner
      .run("repeat", origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
    #expect(effects == [kind, kind])
  }

  private func repeatScopeFile(
    command: String,
  ) async throws -> ConfigurationFile {
    let repeatCommand = #"""
    {"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"repeat-step","name":"Repeat","enabled":true}}}
    """#
    let draft = try await imported([
      row("target", #"{"key":"g","modifiers":["@"]}"#, command: command, options: #""allowRepeat":false,"#),
      row("repeat", #"{"key":".","modifiers":["fn"]}"#, command: repeatCommand, options: #""allowRepeat":false,"#),
    ], bundle: "com.example.Source")
    var file = try #require(draft.document.file)
    var repeatRow = file.configurations[0].groups[0].workflows.removeLast()
    try file.importOriginalKeyboardTriggers(in: "g", layout: .current())
    repeatRow.importedKeyboardRoute = nil
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [repeatRow],
    ))
    try file.importOriginalKeyboardTriggers(in: "global", layout: .current())
    file.requiresActivationReview = false
    return file
  }

  @Test func `ordinary focus action is routed only after separate approval`() async throws {
    let focus = #"""
    {"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal","meta":{"id":"step","enabled":true,"name":"Focus"}}}
    """#
    let draft = try await imported([row("focus", #"{"key":"g","modifiers":["@"]}"#, command: focus)])
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let pending = try ConfigurationWriter.saveImport(draft, at: location, approveAll: true)
    #expect(pending.file?.requiresActivationReview == true)
    let active = try #require(await ConfigurationWriter.prepareActivationApproval(in: pending).document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let expected = try #require(active.approvedImportedKeyboardRoutes(layout: layout)["focus"]?.keys.first?.signature)
    var session = try #require(KeyboardActivation.importedSession(file: active, layout: layout))
    #expect(session.keyDown(
      .init(keyCode: expected.keyCode, flags: CGEventFlags.maskCommand.rawValue),
      isRepeat: false,
      bundle: scope,
    )
    .match == .noMatch)
    #expect(session.keyDown(expected, isRepeat: false, bundle: scope).match == .exact("focus"))
    #expect(try active.workflowForRun("focus").importedOriginalWindowFocus?.kind == .moveFocusToNextWindowGlobal)
  }

  @Test func `original destination survives import approval match and ordinary dispatch`() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let finder = #"""
    "application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder",\#
    "path":"/System/Library/CoreServices/Finder.app"},
    """#
    let disabled = #"{"openCommand":{"path":"other://ignored","meta":{"id":"off","name":"Off","enabled":false}}}"#
    for (path, app) in [(directory.path, finder), ("https://example.invalid/a%2Fb?q=x+y#anchor", "")] {
      let command = #"{"openCommand":{\#(app)"path":"\#(path)","meta":{"id":"on","name":"On","enabled":true}}}"#
      let shortcut = #"{"key":"l","modifiers":["~","@"]}"#
      let fixture = row("destination", shortcut, command: disabled + "," + command, options: #""allowRepeat":false,"#)
      let front = try #require(NSWorkspace.shared.frontmostApplication)
      let bundle = try #require(front.bundleIdentifier)
      let draft = try await imported([fixture], bundle: bundle)
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      #expect(draft.requiresSeparateActivationReview)
      let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
      let file = try #require(approved.file)
      let workflow = try file.workflowForRun("destination")
      #expect(workflow.commands.map(\.isEffectivelyEnabled) == [false, true])
      let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)[workflow.id])
      let key = try #require(route.keys.first?.signature)
      var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
      #expect(session.keyDown(key, isRepeat: false, bundle: "org.example.Other").disposition == .passThrough)
      guard case let .exact(id) = session.keyDown(key, isRepeat: false, bundle: bundle).match else {
        Issue.record("Expected scoped open"); return
      }

      var paths: [String] = []
      let runner = ServiceRunner(frontmostApplication: { front }, recordAction: { action in
        guard case let .originalOpen(open) = action else { Issue.record("Wrong open variant"); return }

        #expect(open.application?.path == (app.isEmpty ? nil : "/System/Library/CoreServices/Finder.app"))
        #expect(open.meta.id == "on")
        paths.append(open.path)
      }, openEditor: {})
      defer { runner.stop() }
      runner.loadConfiguration(approved)
      let pid = front.processIdentifier
      #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
      #expect(paths == [path])
      let collision = try await imported([fixture, row("other", shortcut)])
      #expect(collision.document.file?.hasImportedKeyboardRoutes == false)
    }
  }

  @Test func `global HTTPS sequence yields its shared prefix to scoped workflows`() async throws {
    let front = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(front.bundleIdentifier)
    let path = "https://example.invalid/a%2Fb?q=x+y#anchor"
    let browser = #"""
    "application":{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari",\#
    "path":"/Applications/Safari.app"},
    """#
    try await verifyBrowserRepeat(front: front, bundle: bundle, path: path, browser: browser)
  }

  private func verifyBrowserRepeat(
    front: NSRunningApplication,
    bundle: String,
    path: String,
    browser: String,
  ) async throws {
    let open = #"{"openCommand":{\#(browser)"path":"\#(path)","meta":{"id":"on","name":"Open","enabled":true}}}"#
    let first = #"{"key":"l","modifiers":["fn"]}"#
    let global = row("web", first + #",{"key":"j"}"#, command: open)
    let scoped = row("other", first + #",{"key":"p"}"#, options: #""passthrough":true,"#)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Websites","workflows":[\#(global)]},{"id":"s",\#
    "name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(scoped)]}]}]
    """#
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: imported.document).document
    let file = try #require(approved.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["web"])
    #expect(route.excludedBundleIdentifiers == [scope])
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    let root = route.keys[0].signature, leaf = route.keys[1].signature
    #expect(session.keyDown(root, isRepeat: false, bundle: scope).disposition == .passThrough)
    #expect(session.keyDown(root, isRepeat: false, bundle: bundle).match == .partial)
    #expect(session.keyDown(leaf, isRepeat: false, bundle: scope).match == .noMatch)
    var paths: [String] = []
    let runner = ServiceRunner(frontmostApplication: { front }, recordAction: { action in
      guard case let .originalOpen(command) = action else { Issue.record("Unexpected action"); return }

      #expect(command.application?.bundleIdentifier == "com.apple.Safari")
      paths.append(command.path)
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    for _ in 0 ..< 2 {
      #expect(session.keyDown(root, isRepeat: false, bundle: bundle).match == .partial)
      session.keyUp()
      guard case let .exact(id) = session.keyDown(leaf, isRepeat: false, bundle: bundle).match else {
        Issue.record("Expected global sequence"); return
      }

      #expect(try await runner
        .run(id, origin: .keyboardTrigger(processIdentifier: front.processIdentifier)) == .succeeded)
      #expect(session.keyDown(leaf, isRepeat: true, bundle: bundle).match == .noMatch)
    }
    #expect(paths == [path, path])
    let competing = row("bridge", first + #",{"key":"k"}"#)
    try Data(source.replacingOccurrences(of: global, with: global + "," + competing).utf8).write(to: url)
    let conflict = try await ConfigurationWriter.prepareLegacyImport(from: url)
    #expect(conflict.document.file?.hasImportedKeyboardRoutes == false)
  }

  private func reviewRepeatTarget(
    kind: String,
  ) async throws -> ConfigurationFile {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let focus = #"""
    {"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal","meta":{"id":"step","enabled":true,"name":"Focus"}}}
    """#
    let resize = #"""
    {"windowManagementCommand":{"animationDuration":0,"kind":{"increaseSize":{"by":20,"direction":"leading",\#
    "padding":4,"constrainedToScreen":true}},"meta":{"id":"grow","enabled":true,"name":"Grow"}}}
    """#
    let playback = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a",\#
    "modifiers":["r$"]},{"key":"b"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let command = try #require(["menu": menu, "focus": focus, "resize": resize, "playback": playback][kind])
    return try await repeatScopeFile(command: command)
  }

  private func verifyInitialRepeat(
    app: NSRunningApplication,
    runner: ServiceRunner,
    kind: String,
  ) async throws -> WorkflowRuntime.Origin {
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    #expect(try await runner.run(
      "target",
      origin: origin,
      matchedApplication: app,
      matchedWindowID: kind == "resize" ? 42 : nil,
    ) == .succeeded)
    return origin
  }

  private func recordRepeat(
    action: ServiceRunner.Action,
    file: ConfigurationFile,
    effects: inout [String],
  ) {
    switch action {
    case .originalMenuBar: effects.append("menu")
    case .originalWindowFocus: effects.append("focus")
    case .management: effects.append("resize")
    case let .keyboardSequence(sequence):
      #expect(sequence == file.configurations[0].groups[0].workflows[0].importedKeyboardRoute?
        .generatedKeyboardSequence)
      effects.append("playback")
    default: Issue.record("Unexpected replay action")
    }
  }
}
