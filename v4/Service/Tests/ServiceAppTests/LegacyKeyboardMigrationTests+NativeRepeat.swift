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
  @Test func `busy repeat consumes rapid presses without queuing duplicate effects`() async throws {
    let file = try await globalFunctionLeaves(directory: FileManager.default.temporaryDirectory)
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: .current())["repeat"])
    let key = try #require(route.keys.first)
    let (keyboard, tap) = try playbackKeyboard(RepeatTestApplication())
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var calls: [String] = []
    try keyboard.replace(
      from: ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, _ in calls.append(id) },
    )
    for index in 0 ... 64 {
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let result = tap.deliver(type: event.type, event: event)
        if down || index > 0 { try #require(result == nil) }
      }
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while calls.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(calls == ["repeat"])
  }

  @Test func `repeat replays native previous space and window actions`() async throws {
    let options = #""allowRepeat":false,"#
    let repeatCommand = #"""
    {"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"repeat-step","name":"Repeat","enabled":true}}}
    """#
    let draft = try await imported([
      row("space", #"{"key":";","modifiers":["fn"]}"#, options: options),
      row("last", #"{"key":",","modifiers":["fn"]}"#, options: options),
      row("window", #"{"key":"]","modifiers":["fn"]}"#, options: options),
      row("app", #"{"key":"]","modifiers":["@","fn"]}"#, options: options),
      row("repeat", #"{"key":".","modifiers":["fn"]}"#, command: repeatCommand, options: options),
    ])
    var file = try #require(draft.document.file)
    let repeatRow = file.configurations[0].groups[0].workflows.removeLast()
    let manual = ConfigurationDocument.Workflow(id: "manual-repeat", name: "Repeat", isEnabled: true,
                                                commands: repeatRow.commands)
    file.configurations[0].groups.append(.init(
      id: "global", name: "Global", symbol: "", color: "", isEnabled: true, workflows: [repeatRow, manual],
    ))
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["g", "global"]
    let commands: [ConfigurationDocument.CommandRow.Content] = [
      .navigation(.previousSpace(wrap: true), metadata: .init(id: "space")),
      .navigation(.lastFocusedWindow(acrossSpaces: true), metadata: .init(id: "last")),
      .windowFocus(.init(kind: .moveFocusToPreviousWindowGlobal, meta: .init(id: "window"))),
      .windowFocus(.init(kind: .moveFocusToPreviousWindowFront, meta: .init(id: "app"))),
    ]
    for (index, content) in commands.enumerated() {
      let id = file.configurations[0].groups[0].workflows[index].id
      file.configurations[0].groups[0].workflows[index].requiresTriggerForRun = true
      file.configurations[0].groups[0].workflows[index].commands = [.init(
        id: id,
        name: id,
        isEnabled: true,
        kind: nil,
        content: content,
      )]
    }
    await file.migrateLegacyKeyboardTriggers()
    file.requiresActivationReview = false
    try await checkNativePreviousReplay(
      ConfigurationReader.parse(file.encoded()),
      ids: ["space", "last", "window", "app"],
      repeatID: "repeat",
    )
  }

  func checkNativePreviousReplay(_ document: ConfigurationDocument, ids: [String], repeatID: String) async throws {
    let routes = try #require(document.file).approvedImportedKeyboardRoutes(layout: .current())
    let app = RepeatTestApplication()
    app.bundle = scope
    let (keyboard, tap) = try playbackKeyboard(app)
    var effects = [String](), calls = [String]()
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      secureInput: { false },
      recordAction: { action in
        recordPreviousAction(action, effects: &effects)
      },
      openEditor: { Issue.record("Unexpected editor") },
    )
    defer { keyboard.stop(); keyboard.stopRemapping(); runner.stop() }
    runner.loadConfiguration(document)
    func dispatch(_ id: String, _ pid: pid_t, _ matched: NSRunningApplication?) async {
      let result = try? await runner.run(
        id,
        origin: .keyboardTrigger(processIdentifier: pid),
        matchedApplication: matched,
      )
      #expect(result == .succeeded, "\(id)")
      calls.append(id)
    }
    keyboard.replace(
      from: document,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { await dispatch($0, $1, nil) },
      runMatchedMenu: { await dispatch($0, $1.processIdentifier, $1) },
    )
    for (id, expected) in zip(ids, ["space", "last", "window", "app"]) {
      effects.removeAll()
      for press in [id, repeatID, repeatID] {
        let key = try #require(routes[press]?.keys.first, "\(press): \(routes.keys.sorted())")
        let before = calls.count
        try sendPreviousKey(key: key, tap: tap)
        let deadline = ContinuousClock.now + .seconds(1)
        while calls.count == before, ContinuousClock.now < deadline { await Task.yield() }
        try #require(calls.count == before + 1 && calls.last == press)
        if press == id { await assertManualReplayDenied(runner, target: id) }
      }
      #expect(effects == [expected, expected, expected])
    }
    let before = effects
    try await assertWrongReplayScope(runner, repeatID: repeatID, app: app)
    #expect(effects == before)
  }

  private func assertManualReplayDenied(_ runner: ServiceRunner, target: String) async {
    #expect(runner.repeatHistory.workflowID == target)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("manual-repeat") }
  }

  private func assertWrongReplayScope(
    _ runner: ServiceRunner, repeatID: String, app: RepeatTestApplication,
  ) async throws {
    app.bundle = "org.example.Other"
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run(repeatID, origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
    }
  }

  @Test func `repeat opens or dismisses one notification per press`() async throws {
    let file = try await globalFunctionLeaves(directory: FileManager.default.temporaryDirectory)
    let routes = try file.approvedImportedKeyboardRoutes(layout: .current())
    #expect(routes["repeat"] != nil)
    let app = RepeatTestApplication()
    var effects: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      secureInput: { false },
      recordAction: { action in
        switch action {
        case .notification(.dismissNotification): effects.append("dismiss")
        case .notification(.openNotification): effects.append("open")
        case .notification(.openNotificationDetails): effects.append("details")
        case .originalSystem(.fillAllOpenWindows): effects.append("fill")
        case .originalSystem(.minimizeAllOpenWindows): effects.append("minimize")
        default: Issue.record("Unexpected action")
        }
      },
      openEditor: {},
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    for id in ["open", "details", "repeat", "dismiss", "repeat", "repeat", "fill", "repeat", "minimize", "repeat"] {
      #expect(try await runner.run(
        id,
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: id == "repeat" ? nil : app,
      ) == .succeeded)
    }
    #expect(effects == [
      "open",
      "details",
      "open",
      "dismiss",
      "dismiss",
      "dismiss",
      "fill",
      "fill",
      "minimize",
      "minimize",
    ])
  }

  private func recordPreviousAction(_ action: ServiceRunner.Action, effects: inout [String]) {
    switch action {
    case .space(.adjacent(.previous, wrap: true)): effects.append("space")
    case .lastFocusedWindow(acrossSpaces: true): effects.append("last")
    case .focus(.moveFocusToPreviousWindowGlobal): effects.append("window")
    case .focus(.moveFocusToPreviousWindowFront): effects.append("app")
    default: Issue.record("Unexpected action")
    }
  }

  private func sendPreviousKey(
    key: ConfigurationFile.ImportedKeyboardRoute.Key,
    tap: MachPortSystem.EventTap.Context,
  ) throws {
    for down in [true, false] {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      let forwarded = tap.deliver(type: event.type, event: event)
      if down { #expect(forwarded == nil) }
    }
  }
}
