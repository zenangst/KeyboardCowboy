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
  @Test(
    arguments: [false, true],
    ["success", "changed", "missing", "reserved", "keyboard", "duplicate", "timed", "repeat", "static"],
  )
  func `scoped Fn button sequences pin the first window and never repeat`(double: Bool, scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let root = double ? #"{"key":"⇥","modifiers":["fn"]}"# : space
    let leaf = double ? root : #"{"key":"c"}"#
    let reserved = #"{"key":"p"}"#
    let button = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"\#(scenario == "static" ? "staticText" : "button")",\#
    "compare":{"equals":{}},"properties":["title"],"value":"Fixture"}],"meta":{"id":"press","name":"",\#
    "enabled":true}}}
    """#
    let web = #"{"openCommand":{"path":"https://example.invalid","meta":{"id":"url","name":"Open","enabled":true}}}"#
    var rows = [
      row("button", root + "," + leaf, command: button, options: scenario == "repeat" ? #""allowRepeat":true,"# : ""),
      row(
        "blocked",
        root + "," + (scenario == "duplicate" ? leaf : reserved + (double ? #",{"key":"r"}"# : "")),
        command: #"{"futureCommand":{}}"#,
        options: scenario == "timed" ? #""holdDuration":0.05,"# : "",
      ),
    ]
    if double {
      for id in ["web", "bridge"] { rows.append(row(id, root + #",{"key":"j"}"#, command: web)) }
    }
    let draft = try await imported(rows, bundle: app.bundleIdentifier)
    var file = try windowButtonFile(draft: draft, double: double)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if ["duplicate", "timed", "repeat", "static"].contains(scenario) {
      #expect(!file.hasImportedKeyboardRoutes)
      return
    }
    try await verifyPinnedSequence(
      app: app,
      layout: layout,
      file: file,
      scenario: scenario,
    )
  }

  private func windowButtonFile(
    draft: ConfigurationWriter.LegacyImport,
    double: Bool,
  ) throws -> ConfigurationFile {
    var file = try #require(draft.document.file)
    if double {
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
    }
    #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
    return file
  }

  @Test(arguments: ["grow", "shrink", "clamp", "focus", "stale", "duplicate", "serial", "mixed", "animated", "unknown"])
  func `concurrent resize places four reviewed edges in one frame`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let source = resizeSource(scenario: scenario)
    let repeatCommand = #"""
    {"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"repeat-step","name":"Repeat","enabled":true}}}
    """#
    let draft = try await imported([source], bundle: app.bundleIdentifier)
    var file = try #require(draft.document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    if ["duplicate", "serial", "animated", "mixed", "unknown"].contains(scenario) {
      #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
      return
    }
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["resize"])
    #expect((route.dispatchesRepeat == true) == (scenario != "shrink"))
    let commands = try [#require(route.reviewedResize)] + (route.remainingResizes ?? [])
    #expect(commands.map(\.meta.id) == ["r0", "r1", "r2", "r3"])
    if scenario == "stale" {
      file.configurations[0].groups[0].workflows[0].commands.swapAt(2, 3)
      #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
      return
    }
    let repeatDraft = try await imported([row(
      "repeat",
      #"{"key":".","modifiers":["fn"]}"#,
      command: repeatCommand,
      options: #""allowRepeat":false,"#,
    )])
    var repeatRow = try #require(repeatDraft.document.file?.configurations[0].groups[0].workflows.first)
    repeatRow.importedKeyboardRoute = nil
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [repeatRow],
    ))
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = false
    try await verifyResizeRepeat(
      app: app,
      file: file,
      commands: commands,
      scenario: scenario,
    )
  }

  private func resizeSource(
    scenario: String,
  ) -> String {
    let edges = ["top", "bottom", "trailing", scenario == "duplicate" ? "top" : "leading"]
    let rows = edges.enumerated().map { index, edge in
      let shrink = scenario == "shrink" || (scenario == "mixed" && index == 3)
      let kind = shrink ? "decreaseSize" : "increaseSize"
      let padding = shrink ? "" : scenario == "unknown" ? #""padding":8,"future":true,"# : #""padding":8,"#
      return #"""
      {"windowManagementCommand":{"animationDuration":\#(scenario == "animated" ? 1 : 0),\#
      "kind":{"\#(kind)":{\#(padding)"by":\#(10 + index),"direction":"\#(edge)","constrainedToScreen":true}},\#
      "meta":{"id":"r\#(index)","enabled":true,"name":"Resize"}}}
      """#
    }
    return row(
      "resize",
      #"{"key":"u","modifiers":["@","fn"]}"#,
      command: rows.joined(separator: ","),
      options: scenario == "shrink" ? #""allowRepeat":false,"# : "",
    )
    .replacingOccurrences(
      of: #""name":"Open""#,
      with: #""name":"Open","execution":"\#(scenario == "serial" ? "serial" : "concurrent")""#,
    )
  }

  final class UndatedApp: NSRunningApplication, @unchecked Sendable {
    override var processIdentifier: pid_t { 42 }
    override var bundleIdentifier: String? { "org.example.Undated" }
    override var isTerminated: Bool { false }
    override var launchDate: Date? { nil }
    override func isEqual(_ object: Any?) -> Bool { self === object as AnyObject? }
  }

  @Test(arguments: [true, false], [true, false])
  func `held edge resizing pins the window and stops on release`(repeats: Bool, undated: Bool) async throws {
    verifyShrinkEdges()
    let app = try undated ? UndatedApp() : injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let approved = try await approvedResize(app: app, layout: layout, repeats: repeats)
    let key = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["grow"]?.keys.first)
    var window: CGWindowID = 42
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in window })
    var sent: [Command.WindowManagement.Kind] = []
    var completed = 0
    let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, recordAction: { action in
      guard case let .management(kind) = action else { Issue.record("Unexpected action"); return }

      sent.append(kind)
    }, openEditor: { Issue.record("Unexpected editor") })
    defer { keyboard.stop(); keyboard.stopRemapping(); runner.stop() }
    let origin = try await verifyUnpinnedResize(runner: runner, approved: approved, app: app)
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing window") },
      runWindow: { id, target, value in
        #expect(value == 42)
        defer { completed += 1 }
        do { _ = try await runner.run(
          id,
          origin: origin,
          matchedApplication: target,
          matchedWindowID: value,
        ) } catch { Issue.record(error) }
      },
    )
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    for index in 0 ... 1 {
      event.setIntegerValueField(.keyboardEventAutorepeat, value: Int64(index))
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      window = 43
      if index == 1, !repeats { break }
      let deadline = ContinuousClock.now + .seconds(1)
      while completed <= index, ContinuousClock.now < deadline { await Task.yield() }
      await Task.yield()
    }
    await releaseResizeKey(tap: tap, event: event)
    #expect(sent == Array(
      repeating: .increaseSize(by: 20, direction: .leading, padding: 4, constrainedToScreen: true),
      count: repeats ? 2 : 1,
    ))
  }

  private func verifyShrinkEdges() {
    #expect(ServiceWindowCommands.originalShrinkEdge(.bottom) == .top)
    #expect(ServiceWindowCommands.originalShrinkEdge(.top) == .bottom)
    #expect(ServiceWindowCommands.originalShrinkEdge(.leading) == .leading)
  }

  private func approvedResize(
    app: NSRunningApplication,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    repeats: Bool,
  ) async throws -> ConfigurationDocument {
    let command = #"""
    {"windowManagementCommand":{"animationDuration":0,"kind":{"increaseSize":{"by":20,"direction":"leading",\#
    "padding":4,"constrainedToScreen":true}},"meta":{"id":"grow","enabled":true,"name":"Grow"}}}
    """#
    let options = repeats ? "" : #""allowRepeat":false,"#
    let draft = try await imported(
      [row("grow", #"{"key":"u","modifiers":["$","fn"]}"#, command: command, options: options)],
      bundle: app.bundleIdentifier,
    )
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    return try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  }

  private func verifyPinnedSequence(
    app: NSRunningApplication,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    file: ConfigurationFile,
    scenario: String,
  ) async throws {
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
      .document
    var rules: [KeyboardTriggers.Rule] = []
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let route = try #require(routes["button"])
    #expect(routes.count == 1 && route.reviewedButton != nil && route.claimsSharedPrefix == true && route
      .dispatchesRepeat == nil)
    let blocked = try #require(rules.first { $0.workflowID == "blocked" }?.continuation)
    var window: CGWindowID? = scenario == "missing" ? nil : 42
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in window })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var delivered: [String] = []
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected fallback") },
      runWindow: { id, target, captured in
        #expect(target == app && captured == 42)
        delivered.append(id)
      },
    )
    func stroke(_ key: KeyboardTriggers.Signature, second: Bool) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.keyCode, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      if second, scenario == "keyboard" { event.setIntegerValueField(.keyboardEventKeyboardType, value: 99) }
      let consumed = scenario != "missing"
      #expect((tap.deliver(type: .keyDown, event: event) == nil) == consumed)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
      #expect((tap.deliver(type: .keyDown, event: event) == nil) == consumed)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      event.type = .keyUp
      #expect((tap.deliver(type: .keyUp, event: event) == nil) == consumed)
    }
    try stroke(route.keys[0].signature, second: false)
    if scenario == "changed" { window = 43 }
    for key in scenario == "reserved" ? blocked : [route.keys[1].signature] { try stroke(key, second: true) }
    let deadline = ContinuousClock.now + .seconds(1)
    while scenario == "success", delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    await Task.yield()
    #expect(delivered == (scenario == "success" ? ["button"] : []))
  }

  private func verifyResizeRepeat(
    app: NSRunningApplication,
    file: ConfigurationFile,
    commands: [Command.WindowManagement],
    scenario: String,
  ) async throws {
    var calls = 0
    var focused = true
    var secure = false
    let runner = ServiceRunner(
      frontmostApplication: { focused ? app : nil },
      hasAccessibility: { true },
      focusedButtonWindow: { target in
        WindowFocusTarget(id: 43, pid: target.processIdentifier, launchDate: target.launchDate)
      },
      resizeChain: { kinds, target, id in
        #expect(target == app && id == (calls == 0 ? 42 : 43))
        #expect(kinds == commands.map(\.kind))
        calls += 1
        if scenario == "focus" { focused = false }
        return scenario != "clamp"
      },
      secureInput: { secure },
      openEditor: { Issue.record("Unexpected editor") },
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("resize", origin: origin, matchedApplication: app)
    }
    if scenario == "clamp" || scenario == "focus" {
      await #expect(throws: ServiceIPC.Failure.workflowFailed) {
        try await runner.run("resize", origin: origin, matchedApplication: app, matchedWindowID: 42)
      }
    } else {
      #expect(try await runner
        .run("resize", origin: origin, matchedApplication: app, matchedWindowID: 42) == .succeeded)
      secure = true
      #expect(try await runner.run("repeat", origin: origin) == .noOp)
      #expect(calls == 1)
      secure = false
      #expect(try await runner.run("repeat", origin: origin) == .succeeded)
      #expect(calls == 2)
      return
    }
    #expect(calls == 1)
  }

  private func releaseResizeKey(
    tap: MachPortSystem.EventTap.Context,
    event: CGEvent,
  ) async {
    event.type = .keyUp
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    #expect(tap.deliver(type: .keyUp, event: event) == nil)
    event.type = .keyDown
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    _ = tap.deliver(type: .keyDown, event: event)
    await Task.yield()
  }

  private func verifyUnpinnedResize(
    runner: ServiceRunner,
    approved: ConfigurationDocument,
    app: NSRunningApplication,
  ) async throws -> WorkflowRuntime.Origin {
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("grow", origin: origin, matchedApplication: app)
    }
    return origin
  }
}
