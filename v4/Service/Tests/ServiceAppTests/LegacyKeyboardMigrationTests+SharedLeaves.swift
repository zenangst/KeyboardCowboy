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
  @Test func `shared generated shortcut repeats only while its terminal key is held`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let source = generatedShortcutSource(bundle: bundle)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(source.utf8).write(to: url)
    let (approved, route) = try await approveGeneratedShortcut(bundle: bundle, url: url)
    let (keyboard, context) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    let trace = GeneratedTrace()
    let runner = bindGenerated(app: app, keyboard: keyboard, approved: approved, trace: trace)
    defer { runner.stop() }
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    func send(
      _ type: CGEventType,
      _ key: ConfigurationFile.ImportedKeyboardRoute.Key,
      repeatDown: Bool = false,
    ) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: type == .keyDown))
      event.flags = CGEventFlags(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(app.processIdentifier))
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatDown ? 1 : 0)
      return context.deliver(type: type, event: event) == nil
    }
    func waitFor(_ count: Int) async {
      let deadline = ContinuousClock.now + .seconds(1)
      while trace.completed < count, ContinuousClock.now < deadline { await Task.yield() }
      #expect(trace.completed == count && trace.deliveries.count == count)
      #expect(trace.deliveries.allSatisfy { $0 == route.generatedKeyboardSequence })
    }
    let prefix = route.keys[0], leaf = route.keys[1]
    #expect(try send(.keyDown, prefix))
    #expect(try send(.keyUp, prefix))
    #expect(try send(.keyDown, leaf))
    await waitFor(1)
    #expect(try send(.keyDown, leaf, repeatDown: true))
    await waitFor(2)
    #expect(try send(.keyUp, leaf))
    _ = try send(.keyDown, leaf, repeatDown: true)
    await Task.yield()
    #expect(trace.deliveries.count == 2)

    let edited = try await ConfigurationWriter.prepareEdit(in: approved) {
      $0.configurations[0].groups[1].workflows[0].trigger = nil
    }
    try #require(edited.document.file?.workflowForRun("generated").importedKeyboardRoute == route)
    runner.loadConfiguration(edited.document)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("generated", origin: origin) }
    #expect(trace.deliveries.count == 2)
  }

  private func generatedShortcutSource(
    bundle: String,
  ) -> String {
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"h","modifiers":["$",\#
    "@"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let targets = [row("open", space + #",{"key":"g"}"#), row("other", space + #",{"key":"k"}"#)]
    let scoped = row("generated", space + #",{"key":"h"}"#, command: output)
    return #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Global",\#
    "workflows":[\#(targets.joined(separator: ","))]},{"id":"s","name":"Scoped",\#
    "rule":{"allowedBundleIdentifiers":["\#(bundle)","org.example.Other"]},"workflows":[\#(scoped)]}]}]
    """#
  }

  private func approveGeneratedShortcut(
    bundle: String,
    url: URL,
  ) async throws -> (ConfigurationDocument, ConfigurationFile.ImportedKeyboardRoute) {
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    let updated = try await ConfigurationWriter.prepareEdit(in: draft) {
      try $0.importOriginalKeyboardTriggers(in: "s", layout: layout)
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: updated.document).document
    let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["generated"])
    #expect(route.dispatchesRepeat == true)
    #expect(Set(route.allowedBundles) == [bundle, "org.example.Other"])
    let playback = try #require(route.generatedKeyboardSequence?.layoutPlayback)
    #expect(playback.keys == [.init(label: "h", modifiers: [.shift, .command])])
    return (approved, route)
  }

  @Test(arguments: [
    "success",
    "miss",
    "expansion",
    "suffix",
    "option",
    "escape",
    "silent",
    "delay",
    "repeat",
    "concurrent",
    "stale",
  ])
  func `menu with a literal notification preserves the shell without authorizing it`(_ scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"","enabled":true},"tokens":[{"menuItem":{"name":"Edit"}},\#
    {"menuItem":{"name":"Example"}}]}}
    """#
    let source = notifiedMenuSource(menu: menu, scenario: scenario)
    let draft = try await imported([source], bundle: #require(app.bundleIdentifier))
    var file = try #require(draft.document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let original = file.configurations[0].groups[0].workflows[0]
    #expect(original.importedKeyboardRoute == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let route = file.approvedImportedKeyboardRoutes(layout: layout)["w"]
    guard ["success", "miss", "stale"].contains(scenario) else {
      #expect(route == nil)
      return
    }

    try #require(route?.menuNoticeDigest != nil)
    #expect(route?.dispatchesRepeat == nil)
    #expect(file.activationReview().keyboardOnlyWorkflows.map(\.id) == ["w"])
    #expect(file.activationReview().workflowsRequiringInlineShellApproval.map(\.id) == ["w"])
    let reviewed = file.configurations[0].groups[0].workflows[0].commands
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    #expect(try encoder.encode(reviewed) == encoder.encode(original.commands))
    #expect(reviewed[1].legacyPayload == nil && reviewed[2].pinnedShell != nil)
    if scenario == "stale" {
      var missingScript = file
      missingScript.configurations[0].groups[0].workflows[0].commands[2].keyboardScriptDigest = nil
      #expect(missingScript.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
      try file.setMenuBar(
        at: .init(configurationID: "c", groupID: "g", workflowID: "w"), commandID: "m",
        tokens: [.menuItem(name: "Edit"), .menuItem(name: "Changed")], application: nil,
      )
      file.requiresActivationReview = false
      #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
      return
    }
    try await verifyNotifiedMenu(app: app, file: file, route: route, scenario: scenario)
  }

  private func notifiedMenuSource(
    menu: String,
    scenario: String,
  ) -> String {
    let literal = ["expansion": "$HOME", "option": "-n", "escape": #"\\n"#][scenario] ?? "sample text"
    let extra = scenario == "suffix" ? "; true" : ""
    let meta = scenario == "silent"
      ? ""
      : scenario == "delay" ? #","notification":"capsule","delay":1"# : #","notification":"capsule""#
    let script = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"echo \"\#(literal)\"\#(extra)"}},\#
    "meta":{"id":"s","name":"Done","enabled":true\#(meta)}}}
    """#
    let commands = #"{"futureCommand":{"meta":{"id":"disabled","enabled":false}}},"# + menu + "," + script
    let execution = scenario == "concurrent" ? "concurrent" : "serial"
    return row(
      "w",
      #"{"key":"s","modifiers":["r@"]}"#,
      command: commands,
      options: scenario == "repeat" ? #""allowRepeat":true,"# : "",
    )
    .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"\#(execution)""#)
  }

  @Test(arguments: [
    "pass",
    "owned",
    "different",
    "timed",
    "scoped",
    "repeat",
    "control",
    "controlTimed",
    "controlRetained",
    "controlLateDelay",
  ])
  func `duplicate global continuations never dispatch a standalone scoped menu`(_ scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Close","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Close"}}]}}
    """#
    let control = scenario.hasPrefix("control")
    var file = try await duplicateContinuationFile(bundle: bundle, menu: menu, control: control, scenario: scenario)
    var global = Array(file.configurations[0].groups[0].workflows.dropFirst())
    file.configurations[0].groups[0].workflows.removeLast(3)
    if control, scenario != "controlLateDelay" { global.insert(global.removeLast(), at: 1) }
    if scenario == "scoped" { file.configurations[0].groups[0].workflows.append(global.removeLast()) }
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: global,
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    if scenario == "owned" { try file.importOriginalKeyboardTriggers(in: "global", layout: layout) }
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    #expect(file.requiresActivationReview)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    guard scenario == "pass" || scenario == "owned" || scenario == "control" else {
      #expect(routes["menu"] == nil)
      return
    }

    let route = try #require(routes["menu"])
    #expect(route.allowedBundles == [bundle] && !route.matchesScope("org.example.Outside"))
    #expect(routes["first"] == nil && routes["last"] == nil)
    #expect((routes["sibling"] != nil) == (scenario == "owned"))
    let keys = try #require(route.guardedIncomingPaths?.first)
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var captured: [String] = []
    try replaceDuplicateContinuationKeyboard(keyboard, file: file) { captured.append($0) }
    try deliverDuplicateContinuation(keys: keys, tap: tap, app: app, scenario: scenario)
    let deadline = ContinuousClock.now + .seconds(1)
    while captured.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(captured == ["menu"])
  }

  private func replaceDuplicateContinuationKeyboard(
    _ keyboard: KeyboardActivation,
    file: ConfigurationFile,
    onMatch: @escaping (String) -> Void,
  ) throws {
    try keyboard.replace(
      from: ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected dispatch") },
      runMatchedMenu: { id, _ in onMatch(id) },
    )
  }

  private func deliverDuplicateContinuation(
    keys: [ConfigurationFile.ImportedKeyboardRoute.Key],
    tap: MachPortSystem.EventTap.Context,
    app: NSRunningApplication,
    scenario: String,
  ) throws {
    for (index, key) in (keys + [keys[1]]).enumerated() {
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(app.processIdentifier))
        #expect((tap.deliver(type: event.type, event: event) == nil) == (index == 2 || scenario == "owned"))
      }
    }
  }

  private func duplicateContinuationFile(
    bundle: String,
    menu: String,
    control: Bool,
    scenario: String,
  ) async throws -> ConfigurationFile {
    let prefix = control ? #"{"key":"⇥","modifiers":["^"]},"# : #"{"key":"a","modifiers":["fn"]},"#
    let leaf = control ? #"{"key":"i","modifiers":["^"]}"# : #"{"key":"x","modifiers":["@"]}"#
    let unavailable = #"{"futureCommand":{}}"#
    let draft = try await imported([
      row("menu", leaf, command: menu, options: scenario == "repeat" ? "" : #""allowRepeat":false,"#),
      row("first", prefix + leaf),
      row(
        "last",
        (scenario == "different" ? space + "," : prefix) + leaf,
        command: unavailable,
        options: ["timed", "controlTimed"].contains(scenario) ? #""holdDuration":0.1,"# : #""allowRepeat":false,"#,
      ),
      row(
        "sibling",
        prefix + #"{"key":"z","modifiers":["fn"]}"#,
        options: scenario == "controlRetained" ? #""keepLastPartialMatch":true,"# : control ? #""holdDuration":0.1,"# :
          "",
      ),
    ], bundle: bundle)
    return try #require(draft.document.file)
  }

  private final class GeneratedTrace {
    var deliveries: [Command.KeyboardSequence] = []
    var completed = 0
  }

  private func bindGenerated(
    app: NSRunningApplication,
    keyboard: KeyboardActivation,
    approved: ConfigurationDocument,
    trace: GeneratedTrace,
  ) -> ServiceRunner {
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        if case let .keyboardSequence(sequence) = action {
          trace.deliveries.append(sequence)
        } else { Issue.record("Unexpected non-keyboard action") }
      },
      openEditor: {},
    )
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, pid in
        #expect(id == "generated" && pid == app.processIdentifier)
        do {
          #expect(try await runner.run(id, origin: origin) == .succeeded)
          trace.completed += 1
        } catch { Issue.record(error) }
      },
    )
    return runner
  }

  private func verifyNotifiedMenu(
    app: NSRunningApplication,
    file: ConfigurationFile,
    route: ConfigurationFile.ImportedKeyboardRoute?,
    scenario: String,
  ) async throws {
    var events: [SavedCommandNotification.Event] = []
    var picks = 0
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      presentNotification: { _, event in events.append(event); return true },
      pickOriginalMenuBar: { command, target in
        #expect(command.namedPath == ["Edit", "Example"] && target == app)
        picks += 1
        return scenario == "success"
      },
      openEditor: {},
    )
    defer { runner.stop() }
    let document = try ConfigurationReader.parse(JSONEncoder().encode(file))
    runner.loadConfiguration(document)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("w") }
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var captured: [String] = []
    keyboard.replace(
      from: document,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected generic execution") },
      runMatchedMenu: { id, target in
        #expect(target == app)
        captured.append(id)
      },
    )
    let key = try #require(route?.keys.first)
    for index in 0 ... 2 {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: index != 2))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: index == 1 ? 1 : 0)
      // Like an ordinary scoped menu, consume down and repeat but forward release.
      #expect((tap.deliver(type: event.type, event: event) != nil) == (index == 2))
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while captured.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    try #require(captured == ["w"])
    let result = try await runner.run(
      captured[0],
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    )
    #expect(picks == 1 && result == (scenario == "success" ? .succeeded : .noOp))
    #expect(events == (scenario == "success" ? [.success("Done sample text")] : []))
  }
}
