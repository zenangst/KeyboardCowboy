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
  @Test func `withheld workspace still blocks a literal desktop bridge after reload`() async throws {
    let (_, draft) = try await spaceBridgeFile(
      key: #"{"key":"5","modifiers":["@","fn"]}"#, invocation: "window.move.to-desktop 5", scenario: "workspace",
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let pending = try draft.withholdingIncompleteWorkflows(layout: layout)
    var file = try #require(ConfigurationReader.parse(pending.encoded()).file)
    let group = file.configurations[0].groups[0]
    #expect(group.shortcutReservations?.map(\.id) == ["toggle"])
    #expect(group.shortcutReservations?.first?.generatedModifiers == [.leftCommand])
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "navigate")
    let workflow = try file.workflow(at: address)
    #expect(workflow.keyboardBinding != nil && workflow.spaceBridgeAction == .moveWindowToDesktop(5))
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
      try file.importOriginalKeyboardTrigger(at: address, layout: layout)
    }
    #expect(try file.workflow(at: address).importedKeyboardRoute == nil)
  }

  @Test(arguments: [
    "next --wrap",
    "previous --wrap",
    "back",
    "back --wrap",
    "next --wrap; true",
    "previous --wrap --extra",
    "incoming",
    "repeat",
    "desktop 3",
    "desktop 0",
    "desktop 03",
    "window.move.to-desktop 5",
    "window.move.to-desktop -1",
    "window.move.to-desktop 2 --extra",
    "workspace",
  ])
  func `reviewed Space bridges dispatch native navigation only for exact owners`(_ scenario: String) async throws {
    let move = scenario.hasPrefix("window.") || scenario == "workspace"
    let key = move ? #"{"key":"5","modifiers":["@","fn"]}"# : #"{"key":"j","modifiers":["fn"]}"#
    let suffix = ["incoming", "repeat"].contains(scenario) ? "back" : scenario
    let invocation = scenario == "workspace" ? "window.move.to-desktop 5" : (move ? suffix : "space." + suffix)
    let (bridge, importedFile) = try await spaceBridgeFile(key: key, invocation: invocation, scenario: scenario)
    var file = importedFile
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "navigate")
    await file.migrateLegacyKeyboardTriggers()
    #expect(try file.workflow(at: address).importedKeyboardRoute == nil)
    guard ["next --wrap", "previous --wrap", "back", "desktop 3", "window.move.to-desktop 5"].contains(scenario) else {
      #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
        try file.importOriginalKeyboardTrigger(
          at: address,
          layout: layout,
        )
      }
      return
    }

    try file.importOriginalKeyboardTrigger(at: address, layout: layout)
    #expect(file.requiresActivationReview && file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    #expect(file.activationReview().keyboardOnlyWorkflows.map(\.id).contains("navigate"))
    #expect(file.activationReview().workflowsRequiringInlineShellApproval.map(\.id).contains("navigate"))
    let reviewed = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(file.encoded()))
    let app = try injectedKeyboardTarget()
    try await verifySpaceEffects(app: app, scenario: scenario, document: reviewed.document)
    file = try #require(reviewed.document.file)
    var preferred = file
    preferred.configurations[0].preferredImportedKeyboardGroupIDs = ["g"]
    #expect(preferred.approvedImportedKeyboardRoutes(layout: layout)["navigate"] == nil)
    try await verifySpaceKey(app: app, file: file, layout: layout, document: reviewed.document)
    let replacement = bridge.replacingOccurrences(
      of: invocation,
      with: suffix == "back" ? "space.next --wrap" : "space.back",
    )
    let changed = try await imported([replacement])
    var stale = file
    stale.configurations[0].groups[0].workflows[1].commands = try #require(changed.document.file)
      .workflow(at: address)
      .commands
    #expect(stale.approvedImportedKeyboardRoutes(layout: layout)["navigate"] == nil)
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["navigate"] == nil)
  }

  @Test(arguments: [
    "left",
    "right",
    "up",
    "down",
    "next-in-app",
    "previous-in-app",
    "next-in-space",
    "previous-in-space",
    "cycle-stack",
    "previous-in-stack",
    "left; true",
    "left --detach",
    "unknown",
  ])
  func `reviewed focus bridge runs only its native command and never authorizes shell`(_ suffix: String) async throws {
    var file = try await focusBridgeFile(suffix: suffix)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "focus")
    let shell = try #require(file.workflow(at: address).commands[0].pinnedShell)
    let expected: [String: Command.WindowFocus.Kind] = [
      "left": .moveFocusToNextWindowOnLeft, "right": .moveFocusToNextWindowOnRight,
      "up": .moveFocusToNextWindowUpwards, "down": .moveFocusToNextWindowDownwards,
      "next-in-app": .moveFocusToNextWindowFront, "previous-in-app": .moveFocusToPreviousWindowFront,
      "next-in-space": .moveFocusToNextWindowGlobal, "previous-in-space": .moveFocusToPreviousWindowGlobal,
      "cycle-stack": .moveFocusToNextWindowInStack, "previous-in-stack": .moveFocusToPreviousWindowInStack,
    ]
    guard let kind = expected[suffix] else {
      #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
        try file.importOriginalKeyboardTrigger(
          at: address,
          layout: layout,
        )
      }
      return
    }

    try file.importOriginalKeyboardTrigger(at: address, layout: layout)
    #expect(file.requiresActivationReview && file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let review = file.activationReview()
    #expect(review.keyboardOnlyWorkflows.map(\.id).contains("focus"))
    #expect(review.workflowsRequiringInlineShellApproval.map(\.id).contains("focus"))
    file.requiresActivationReview = false
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["focus"])
    #expect(route.windowFocusKind == kind && route.focusBridge?.incoming.count == 1)
    #expect(try file.workflow(at: address).commands[0].pinnedShell == shell)
    try await verifyFocusBridge(file: file, route: route, suffix: suffix, kind: kind)
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["focus"] == nil)
  }

  private func focusBridgeFile(
    suffix: String,
  ) async throws -> ConfigurationFile {
    let key = #"{"key":"h","modifiers":["fn"]}"#
    let source = #"""
    #!/bin/zsh\nexec \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run window.focus.\#(suffix)
    """#
    let command = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"\#(source)"}},"meta":{"id":"bridge",\#
    "name":"Focus","enabled":true}}}
    """#
    let bridge = row("focus", key, command: command, options: #""allowRepeat":false,"#)
      .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"serial""#)
    let draft = try await imported([row("older", key), row("incoming", space + "," + key), bridge])
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].rule = nil
    return file
  }

  @Test(arguments: ["exact", "suffix", "path", "repeat", "timed", "conflict", "concurrent", "sibling"])
  func `pinned dismissal bridge only dispatches native dismissal as a reviewed leaf`(
    _ scenario: String,
  ) async throws {
    let draft = try await dismissalDraft(scenario: scenario)
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].rule = nil
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["dismiss"] == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    let review = file.activationReview()
    file.requiresActivationReview = false
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    guard scenario == "exact" else {
      #expect(routes["dismiss"] == nil)
      return
    }

    let route = try #require(routes["dismiss"])
    #expect(route.dismissalBridgeDigest != nil && route.sharedDismissal?.id == "bridge")
    #expect(review.keyboardOnlyWorkflows.map(\.id).contains("dismiss"))
    #expect(review.workflowsRequiringInlineShellApproval.map(\.id).contains("dismiss"))
    #expect(file.configurations[0].groups[0].workflows[1].commands.first?.pinnedShell != nil)
    var active = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    for key in route.keys.dropLast() {
      #expect(active.receive(key.signature, at: .zero, frontmostBundleIdentifier: scope) == .partial)
    }
    #expect(active.receive(route.keys[2].signature, at: .zero, frontmostBundleIdentifier: scope) == .exact("dismiss"))
    let app = try injectedKeyboardTarget()
    var effects = 0
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        if case .notification(.dismissNotification) = action { effects += 1 } else { Issue.record("Unexpected action") }
      },
      openEditor: {},
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    _ = try await runner.run(
      "dismiss",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    )
    #expect(effects == 1)
    file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = nil
    rules.removeAll()
    _ = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    #expect(session.receive(route.keys[0].signature, at: .zero, frontmostBundleIdentifier: scope) == .noMatch)
  }

  private func dismissalDraft(
    scenario: String,
  ) async throws -> ConfigurationWriter.LegacyImport {
    let keys = space + #",{"key":"n","modifiers":["fn"]},{"key":"d","modifiers":["fn"]}"#
    let source = #"""
    #!/bin/zsh\nexec \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run \#
    system.notifications.dismiss
    """#
    let script = scenario == "path" ? source
      .replacingOccurrences(of: "/Applications", with: "/Other") : source + (scenario == "suffix" ? "; true" : "")
    let command = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"\#(script)"}},"meta":{"id":"bridge",\#
    "name":"Dismiss","enabled":true}}}
    """#
    let options = scenario == "repeat"
      ? ""
      : scenario == "timed" ? #""allowRepeat":false,"holdDuration":0.1,"# : #""allowRepeat":false,"#
    let execution = scenario == "concurrent" ? "concurrent" : "serial"
    let bridge = row("dismiss", keys, command: command + (scenario == "sibling" ? "," + open : ""), options: options)
      .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"\#(execution)""#)
    let folder = #"{"openCommand":{"path":"/","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    var rows = [row("owner", space + #",{"key":"f"},{"key":"a"}"#, command: folder), bridge]
    if scenario == "conflict" { rows.append(row("later", keys, command: #"{"futureCommand":{}}"#)) }
    return try await imported(rows)
  }

  private func verifyFocusBridge(
    file: ConfigurationFile,
    route: ConfigurationFile.ImportedKeyboardRoute,
    suffix: String,
    kind: Command.WindowFocus.Kind,
  ) async throws {
    let app = try injectedKeyboardTarget()
    var effects = [Command.WindowFocus.Kind]()
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        if case let .focus(kind) = action { effects.append(kind) } else { Issue.record("Unexpected action") }
      },
      openEditor: {},
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(file.encoded()))
    _ = try await runner.run(
      "focus",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    )
    #expect(effects == [kind])
    if suffix == "left" {
      let (keyboard, tap) = try playbackKeyboard(app)
      defer { keyboard.stop(); keyboard.stopRemapping() }
      var delivered: [String] = []
      try keyboard.replace(
        from: ConfigurationReader.parse(file.encoded()),
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected fallback") },
        runMatchedMenu: { id, _ in delivered.append(id) },
      )
      let prefix = try #require(route.focusBridge?.incoming.first?.prefix)
      for (index, stroke) in [prefix, route.keys[0], route.keys[0]].enumerated() {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true))
        event.flags = .init(rawValue: stroke.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect((tap.deliver(type: .keyDown, event: event) == nil) == (index == 2))
        event.type = .keyUp
        _ = tap.deliver(type: .keyUp, event: event)
      }
      let deadline = ContinuousClock.now + .seconds(1)
      while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
      #expect(delivered == ["focus"])
    }
  }

  private func spaceBridgeFile(
    key: String,
    invocation: String,
    scenario: String,
  ) async throws -> (String, ConfigurationFile) {
    let source = #"""
    #!/bin/zsh\nexec \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run \#(invocation)
    """#
    let command = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"\#(source)"}},"meta":{"id":"bridge",\#
    "name":"Space","enabled":true}}}
    """#
    let bridge = row("navigate", key, command: command, options: scenario == "repeat" ? "" : #""allowRepeat":false,"#)
      .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"serial""#)
    var rows = [row("older", key), bridge]
    if scenario == "incoming" { rows.append(row("incoming", space + "," + key)) }
    if scenario == "workspace" {
      let workspace = #"""
      {"bundledCommand":{"kind":{"workspace":{"command":{"id":"workspace","applications":[],\#
      "appToggleModifiers":["@"],"hideOtherApps":false}}},"meta":{"id":"ws","name":"Workspace","enabled":false}}}
      """#
      rows.append(row("toggle", #"{"key":"5","modifiers":["fn"]}"#, command: open + "," + workspace))
    }
    let draft = try await imported(rows)
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].rule = nil
    return (bridge, file)
  }

  private func verifySpaceEffects(
    app: NSRunningApplication,
    scenario: String,
    document: ConfigurationDocument,
  ) async throws {
    var effects = [String]()
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        switch action {
        case .space(.adjacent(.next, wrap: true)): effects.append("next --wrap")
        case .space(.adjacent(.previous, wrap: true)): effects.append("previous --wrap")
        case .space(.back): effects.append("back")
        case .space(.desktop(3)): effects.append("desktop 3")
        case .moveWindowToDesktop(5): effects.append("window.move.to-desktop 5")
        default: Issue.record("Unexpected effect")
        }
      },
      openEditor: {},
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    _ = try await runner.run(
      "navigate",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    )
    #expect(effects == [scenario])
  }

  private func verifySpaceKey(
    app: NSRunningApplication,
    file: ConfigurationFile,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    document: ConfigurationDocument,
  ) async throws {
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var delivered: [String] = []
    keyboard.replace(
      from: document,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected fallback") },
      runMatchedMenu: { id, _ in delivered.append(id) },
    )
    let stroke = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["navigate"]?.keys.first)
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true))
    event.flags = .init(rawValue: stroke.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    event.type = .keyUp
    _ = tap.deliver(type: .keyUp, event: event)
    let deadline = ContinuousClock.now + .seconds(1)
    while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(delivered == ["navigate"])
  }
}
