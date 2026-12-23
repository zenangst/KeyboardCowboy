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
  @Test func `standalone playback distinguishes exact press from inherited edges and requires review`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let (output, approved) = try await approvedPlaybackFixture(bundle: bundle, layout: layout)
    let routes = try reviewedPlaybackRoutes(bundle: bundle, layout: layout, output: output, approved: approved)
    let (keyboard, context) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var deliveries: [Command.KeyboardSequence] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      postKeyboardSequence: { sequence, _, target in
        #expect(target == app)
        deliveries.append(sequence)
        return true
      },
      openEditor: {},
    )
    defer { runner.stop() }
    try await bindPlayback(app: app, approved: approved, keyboard: keyboard, runner: runner)
    let key = try #require(routes["timed"]?.keys.first)
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(context.deliver(type: .keyDown, event: event) == nil)
    let deadline = ContinuousClock.now + .seconds(2)
    while deliveries.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(context.deliver(type: .keyDown, event: event) == nil)
    event.type = .keyUp
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    _ = context.deliver(type: .keyUp, event: event)
    await Task.yield()
    #expect(deliveries.count == 1)
    #expect(deliveries.first?.layoutPlayback?.keys == [.init(label: "a", modifiers: [.rightShift]), .init(label: "b")])
  }

  private func approvedPlaybackFixture(
    bundle: String,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) async throws -> (String, ConfigurationDocument) {
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a",\#
    "modifiers":["r$"]},{"key":"b"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let once = #""allowRepeat":false,"#
    func chord(_ key: String) -> String { #"{"key":"\#(key)","modifiers":["r@"]}"# }
    let draft = try await imported([
      row("play", chord("g"), command: output, options: once),
      row("repeat", chord("h"), command: output),
      row(
        "unknown",
        chord("i"),
        command: output.replacingOccurrences(of: #""b""#, with: #""unresolved-key""#),
        options: once,
      ),
      row("submit", chord("j"), command: output.replacingOccurrences(of: #""b""#, with: #""↩""#), options: once),
      row("bare", #"{"key":"k"}"#, command: output, options: once),
      row("incoming", chord("l"), command: output, options: once),
      row("path", chord("v") + "," + chord("l"), command: #"{"futureCommand":{}}"#),
      row("timed", chord("m"), command: output, options: once + #""holdDuration":0.1,"#),
      row("invalid", chord("o"), command: output, options: once + #""holdDuration":true,"#),
      row("enter", chord("p"), command: output.replacingOccurrences(of: #""b""#, with: #""⌅""#)),
      row("competing", chord("n"), command: output, options: once),
      row("blocked", chord("n"), command: #"{"futureCommand":{}}"#),
    ], bundle: bundle)
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    #expect(pending.file?.requiresActivationReview == true)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    return (output, approved)
  }

  private func reviewedPlaybackRoutes(
    bundle: String,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    output: String,
    approved: ConfigurationDocument,
  ) throws -> [String: ConfigurationFile.ImportedKeyboardRoute] {
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["play", "repeat", "timed"])
    #expect(routes["repeat"]?.usesPlaybackEdges == true)
    #expect(routes["timed"]?.playbackHoldDuration == 0.1)
    #expect(routes["timed"]?.prefixHoldMilliseconds == nil)
    let route = try #require(routes["play"])
    #expect(route.isStandalonePlayback && route.dispatchesRepeat == nil)
    var changed = try #require(approved.file)
    changed.configurations[0].groups[0]
      .rule = .init(#"{"allowedBundleIdentifiers":["\#(bundle)","org.example.other"]}"#)
    #expect(changed.approvedImportedKeyboardRoutes(layout: layout)["play"] == nil)
    #expect(changed.legacyKeyboardRoutes(layout: layout, requireMarker: false)["play"]?.allowedBundles.count == 2)
    changed = try #require(approved.file)
    changed.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = .init(output.replacingOccurrences(
      of: "Playback",
      with: "Changed",
    ))
    #expect(changed.approvedImportedKeyboardRoutes(layout: layout)["play"] == nil)
    changed = try #require(approved.file)
    try changed.setCommandEnabled(
      false,
      commandID: "keys",
      at: .init(configurationID: "c", groupID: "g", workflowID: "play"),
    )
    #expect(changed.legacyKeyboardRoutes(layout: layout, requireMarker: false)["play"] == nil)
    return routes
  }

  private func bindPlayback(
    app: NSRunningApplication,
    approved: ConfigurationDocument,
    keyboard: KeyboardActivation,
    runner: ServiceRunner,
  ) async throws {
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("play", origin: origin) }
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run(
      "repeat",
      origin: origin,
      matchedApplication: app,
    ) }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing captured target") },
      runMatchedMenu: { id, target in
        do {
          _ = try await runner.run(id, origin: origin, matchedApplication: target)
        } catch { Issue.record(error) }
      },
    )
  }

  @Test func `held standalone playback releases every saved arrow on reload and never queues a tap`() async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"↓"},{"key":"↓"}]}}},\#
    "meta":{"id":"keys","enabled":true,"name":"Page"}}}
    """#
    let draft = try await imported(
      [row("page", #"{"key":"j","modifiers":["^"]}"#, command: output)],
      bundle: app.bundleIdentifier,
    )
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let key = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["page"]?.keys.first)
    var posted: [CGEvent] = []
    let (keyboard, context) = try playbackKeyboard(app) { posted.append($0) }
    defer { keyboard.stop(); keyboard.stopRemapping() }
    func reload() {
      keyboard.replace(
        from: approved,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected queued tap") },
        runMatchedMenu: { _, _ in Issue.record("Unexpected queued tap") },
      )
    }
    reload()
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(context.deliver(type: .keyDown, event: event) == nil)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(context.deliver(type: .keyDown, event: event) == nil)
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyDown, .keyDown])
    reload()
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyDown, .keyDown, .keyUp, .keyUp])
    #expect(posted
      .allSatisfy {
        $0.getIntegerValueField(.keyboardEventKeycode) == kVK_DownArrow && $0.flags.contains(.maskNumericPad)
      })
    #expect(posted.allSatisfy { $0.getIntegerValueField(.keyboardEventAutorepeat) == 0 })
    _ = context.deliver(type: .keyDown, event: event)
    #expect(posted.count == 6)
  }

  @Test(arguments: [false, true], ["success", "stale", "unknown", "disabled", "mixed", "miss"])
  func `native button predicates require separate window bound keyboard review`(
    suffix: Bool,
    scenario: String,
  ) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try await buttonPredicateFile(app: app, scenario: scenario, suffix: suffix)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    if ["unknown", "disabled", "mixed"].contains(scenario) {
      #expect(routes.isEmpty)
      return
    }
    let predicate = try #require(routes["predicate"]?.buttonPredicate)
    #expect(predicate == (suffix ? .menuDescriptionSuffix("Options") : .anyTitle(["One", "Two"])))
    #expect(file.activationReview().keyboardOnlyWorkflows.map(\.id) == ["predicate"])
    if scenario == "stale" {
      try file.setButtonPredicate(
        at: .init(configurationID: "c", groupID: "g", workflowID: "predicate"), commandID: "p",
        predicate: suffix ? .menuDescriptionSuffix("Changed") : .anyTitle(["Two", "One"]),
      )
      file.requiresActivationReview = false
      #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
      return
    }
    var attempts = 0
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      pressPredicate: { match, target, window in
        #expect(match == predicate && target == app && window == 42)
        attempts += 1
        return scenario != "miss"
      },
      openEditor: {},
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    try await verifyButtonPredicate(app: app, runner: runner, scenario: scenario)
    #expect(attempts == 1)
  }

  private func buttonPredicateFile(
    app: NSRunningApplication,
    scenario: String,
    suffix: Bool,
  ) async throws -> ConfigurationFile {
    let first = #"{"id":"a","kind":"*","compare":{"equals":{}},"properties":["title"],"value":"One"}"#
    let second = #"{"id":"b","kind":"*","compare":{"equals":{}},"properties":["title"],"value":"Two"}"#
    let menu = #"""
    {"id":"m","kind":"menuButton","compare":{"hasSuffix":{}},"properties":["description"],"value":"Options"}
    """#
    let predicates = scenario == "mixed" ? first + "," + menu : suffix ? menu : first + "," + second
    let extra = scenario == "unknown" ? #""extra":1,"# : ""
    let command = #"""
    {"uiElementCommand":{\#(extra)"meta":{"id":"p","enabled":\#(scenario != "disabled"),"name":""},\#
    "predicates":[\#(predicates)]}}
    """#
    let draft = try await imported(
      [
        row("predicate", #"{"key":"k","modifiers":["@"]}"#, command: command)
          .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"concurrent""#),
      ],
      bundle: app.bundleIdentifier,
    )
    var file = try #require(draft.document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    return file
  }

  private func verifyButtonPredicate(
    app: NSRunningApplication,
    runner: ServiceRunner,
    scenario: String,
  ) async throws {
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("predicate") }
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run(
      "predicate",
      origin: origin,
      matchedApplication: app,
    ) }
    if scenario == "miss" {
      await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run(
        "predicate",
        origin: origin,
        matchedApplication: app,
        matchedWindowID: 42,
      ) }
    } else {
      #expect(try await runner
        .run("predicate", origin: origin, matchedApplication: app, matchedWindowID: 42) == .succeeded)
    }
  }
}
