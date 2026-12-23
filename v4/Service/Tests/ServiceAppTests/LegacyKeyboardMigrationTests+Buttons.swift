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
  @Test(arguments: ["focus", "next"])
  func `another shortcut interrupts a stalled static text search without waiting`(_ next: String) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let text = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"staticText","compare":{"equals":{}},"properties":["value"],\#
    "value":"Fixture"}],"meta":{"id":"press","enabled":true,"name":"Press"}}}
    """#
    let draft = try await imported([
      row("search", #"{"key":"t","modifiers":["r@"]}"#, command: text),
      row("next", #"{"key":"b","modifiers":["r@"]}"#, command: text),
    ], bundle: app.bundleIdentifier)
    var file = try #require(draft.document.file)
    let focus = #"""
    {"id":"step","name":"Focus","content":{"windowFocus":{"_0":{"kind":"moveFocusToNextWindowOnLeft",\#
    "meta":{"id":"step","enabled":true,"name":"Focus"}}}}}
    """#
    let other = try await imported(
      [row("focus", #"{"key":"h","modifiers":["fn"]}"#, options: #""allowRepeat":false,"#)],
      groupID: "global",
    )
    var group = try #require(other.document.file?.configurations[0].groups[0])
    group.workflows[0].commands = try [JSONDecoder().decode(
      ConfigurationDocument.CommandRow.self,
      from: Data(focus.utf8),
    )]
    group.rule = nil
    file.configurations[0].groups.append(group)
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["global"]
    await file.migrateLegacyKeyboardTriggers()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(file.encoded()))
      .document
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["focus", "search", "next"])
    try await verifySearchInterruption(app: app, approved: approved, routes: routes, next: next)
  }

  private func verifySearchInterruption(
    app: NSRunningApplication,
    approved: ConfigurationDocument,
    routes: [String: ConfigurationFile.ImportedKeyboardRoute],
    next: String,
  ) async throws {
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in 42 })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var trace: [String] = []
    var blocked: CheckedContinuation<Void, Never>?
    defer { blocked?.resume() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, _ in trace.append(id) },
      runWindow: { id, _, _ in
        trace.append(id)
        guard id == "search" else { return }

        await withCheckedContinuation { blocked = $0 }
        trace.append(Task.isCancelled ? "cancelled" : "stale effect")
      },
    )
    func press(_ id: String) throws {
      let key = try #require(routes[id]?.keys.first)
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let result = tap.deliver(type: event.type, event: event)
        if down { #expect(result == nil) }
      }
    }
    try press("search")
    let deadline = ContinuousClock.now + .seconds(1)
    while trace.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    try press(next)
    while trace.count < 2, ContinuousClock.now < deadline { await Task.yield() }
    #expect(trace == ["search", next])
    blocked?.resume()
    blocked = nil
    while trace.count < 3, ContinuousClock.now < deadline { await Task.yield() }
    #expect(trace == ["search", next, "cancelled"])
  }

  @Test func `scoped button captures the original window once and requires explicit review`() async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let button = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},\#
    "properties":["description"],"value":"Fixture"}],"meta":{"id":"press","enabled":true,"name":"Press"}}}
    """#
    let draft = try await scopedButtonDraft(bundle: bundle, button: button)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    var file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["button", "wildcard", "radio", "static"])
    #expect(routes["static"]?.reviewedButton?.role == .staticText)
    #expect(routes["wildcard"]?.reviewedButton?.role == .wildcard)
    #expect(routes["radio"]?.reviewedButton?.role == .radioButton)
    #expect(routes["button"]?.reviewedButton?.role == .menuButton)
    #expect(routes.values.allSatisfy { $0.reviewedButton?.predicateID == "p" })
    let bare = try #require(file.configurations[0].groups[0].workflows.last?.commands.first)
    #expect(bare.editableUIElementButton?.predicateID == "p" && bare.legacyPayload == nil)
    let key = try #require(routes["button"]?.keys.first)
    file.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = .init(button.replacingOccurrences(
      of: "Fixture",
      with: "Changed",
    ))
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["button"] == nil)
    try await verifyPinnedButton(app: app, approved: approved, key: key)
  }

  private func scopedButtonDraft(
    bundle: String,
    button: String,
  ) async throws -> ConfigurationWriter.LegacyImport {
    let draft = try await imported([
      row(
        "button",
        #"{"key":"i","modifiers":["r@"]}"#,
        command: button.replacingOccurrences(of: "button", with: "menuButton").replacingOccurrences(
          of: "description",
          with: "identifier",
        ),
      ),
      row(
        "wildcard",
        #"{"key":"b","modifiers":["r@"]}"#,
        command: button.replacingOccurrences(of: "button", with: "*"),
      ),
      row(
        "radio",
        #"{"key":"r","modifiers":["r@"]}"#,
        command: button.replacingOccurrences(of: "button", with: "radioButton"),
      ),
      row(
        "static",
        #"{"key":"t","modifiers":["r@"]}"#,
        command: button.replacingOccurrences(of: "button", with: "staticText").replacingOccurrences(
          of: "description",
          with: "value",
        ),
      ),
      row("bare", #"{"key":"c"}"#, command: button),
    ], bundle: bundle)
    #expect(draft.document.file?.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
    return draft
  }

  private func verifyPinnedButton(
    app: NSRunningApplication,
    approved: ConfigurationDocument,
    key: ConfigurationFile.ImportedKeyboardRoute.Key,
  ) async throws {
    var window: CGWindowID? = 42
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in window })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var captured: [CGWindowID] = []
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing window") },
      runWindow: { id, target, value in
        #expect(id == "button" && target == app)
        captured.append(value)
      },
    )
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    // Re-press before the first window operation gets a chance to finish.
    for _ in 0 ..< 3 {
      event.type = .keyUp
      #expect(tap.deliver(type: .keyUp, event: event) == nil)
      let plain = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      plain.flags = .maskNonCoalesced
      plain.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(tap.deliver(type: .keyDown, event: plain) != nil)
      plain.type = .keyUp
      #expect(tap.deliver(type: .keyUp, event: plain) != nil)
      event.type = .keyDown
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
    }
    window = nil
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    let deadline = ContinuousClock.now + .seconds(2)
    while captured.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(captured == [42])
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    event.type = .keyUp
    _ = tap.deliver(type: .keyUp, event: event)
    event.type = .keyDown
    #expect(tap.deliver(type: .keyDown, event: event) != nil)
  }

  @Test(
    arguments: [false, true],
    [
      "capsule",
      "bezel",
      "commandPanel",
      "unknown",
      "repeat",
      "submit",
      "later",
      "disabled",
      "stale",
      "zero",
      "reviewed",
    ],
  )
  func `notified playback requires the last scoped claim and one reviewed press`(
    opaque: Bool,
    scenario: String,
  ) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let notification = ["capsule", "bezel", "commandPanel", "unknown"].contains(scenario) ? scenario : "capsule"
    let file = try await notifiedPlaybackFile(
      app: app,
      layout: layout,
      notification: notification,
      scenario: scenario,
      opaque: opaque,
    )
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    guard ["capsule", "bezel", "commandPanel"].contains(scenario) else {
      #expect(routes["play"] == nil)
      return
    }

    let sequence = try #require(routes["play"]?.generatedKeyboardSequence)
    #expect(routes["other"] == nil && sequence.meta.notification?.rawValue == notification)
    #expect(file.activationReview().keyboardOnlyWorkflows.contains { $0.id == "play" } == opaque)
    var events: [SavedCommandNotification.Event] = []
    var posts = 0
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      presentNotification: { _, event in events.append(event); return true },
      postKeyboardSequence: { sent, _, target in
        #expect(sent == sequence && target == app)
        posts += 1
        return true
      },
      openEditor: {},
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    if opaque { await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("play") } }
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("play", origin: origin) }
    #expect(try await runner.run("play", origin: origin, matchedApplication: app) == .succeeded)
    #expect(posts == 1 && events == [.success("Playback")])
  }

  @Test func `scoped notified review ignores nested IDs but expires on playback changes`() async throws {
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    var file = try await notifiedPlaybackFile(
      app: injectedKeyboardTarget(), layout: layout, notification: "capsule", scenario: "capsule", opaque: false,
    )
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "play")
    try file.editWorkflow(at: address) { $0.preventsManualExecution = true }
    let owners = file.approvedImportedKeyboardRoutes(layout: layout)
    try #require(owners["play"] != nil && owners["other"] == nil)
    for label in ["b", "x"] {
      let playback = Command.KeyboardSequence.LayoutPlayback(keys: [
        .init(label: "a", modifiers: [.control], shortcutID: "first"), .init(label: label, shortcutID: "second"),
      ], iterations: 1)
      try file.setLayoutPlayback(at: address, commandID: "keys", playback: playback)
      file = try #require(ConfigurationReader.parse(file.encoded()).file)
      #expect(file.requiresActivationReview)
      let workflow = try file.workflow(at: address)
      let saved = try #require(workflow.commands[0].editableKeyboardSequence)
      #expect(saved.layoutPlayback == playback && saved.meta.notification == .capsule)
      #expect(!workflow.executionSupport.isRunnable && !workflow.hasOnlyRepeatableCommands)
      #expect((workflow.importedKeyboardRoute != nil) == (label == "b"))
      file.requiresActivationReview = false
      #expect(file.approvedImportedKeyboardRoutes(layout: layout) == (label == "b" ? owners : [:]))
    }
  }

  private func notifiedPlaybackFile(
    app: NSRunningApplication,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    notification: String,
    scenario: String,
    opaque: Bool,
  ) async throws -> ConfigurationFile {
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a","modifiers":["^"]},\#
    {"key":"\#(scenario == "submit" ? "↩" : "b")"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback",\#
    "notification":"\#(notification)"}}}
    """#
    let key = #"{"key":"g","modifiers":["@"]}"#
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","enabled":true,"name":"Choose"},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let savedOutput = scenario == "zero" ? output
      .replacingOccurrences(of: "iterations\":1", with: "iterations\":0") : output
    let play = row("play", key, command: savedOutput, options: scenario == "repeat" ? "" : #""allowRepeat":false,"#)
    let other = row("other", key, command: menu)
    let draft = try await imported(scenario == "later" ? [play, other] : [other, play], bundle: app.bundleIdentifier)
    var file = try #require(draft.document.file)
    let index = scenario == "later" ? 0 : 1
    #expect(file.configurations[0].groups[0].workflows[index].importedKeyboardRoute == nil)
    if opaque {
      let saved = #"""
      {"id":"keys","kind":"keyboardCommand","name":"Playback","isEnabled":true,"content":{"unsupported":{}}}
      """#
      var archived = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(saved.utf8))
      archived.legacyPayload = .init(savedOutput)
      file.configurations[0].groups[0].workflows[index].commands = [archived]
    }
    if scenario == "reviewed" {
      let earlier = try await imported([other], bundle: app.bundleIdentifier)
      let marker = try #require(earlier.document.file?.configurations[0].groups[0].workflows[0].importedKeyboardRoute)
      file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = marker
    }
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    if scenario == "disabled" {
      try file.setCommandEnabled(
        false,
        commandID: "keys",
        at: .init(configurationID: "c", groupID: "g", workflowID: "play"),
      )
    } else if scenario == "stale" {
      file.configurations[0].groups[0].workflows[index].commands[0].legacyPayload = .init(output.replacingOccurrences(
        of: "Playback",
        with: "Changed",
      ))
    }
    return file
  }
}
