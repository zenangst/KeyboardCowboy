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
  @Test(arguments: [false, true], [false, true])
  func `scoped two stroke shortcuts dispatch pairs and approved menus without fallback`(
    remappedControl: Bool,
    approvedMenu: Bool,
  ) async throws {
    let (app, approved) = try await twoStrokeApproval(approvedMenu: approvedMenu)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout)
    let expectedRoutes: Set = ["plain", "held-modifier", "standalone", "sibling-standalone"]
    try #require(Set(routes.keys) == expectedRoutes.union(approvedMenu ? ["menu-sibling"] : []))
    let plain = try #require(routes["plain"])
    #expect(plain.claimsSharedPrefix == true && plain.dispatchesRepeat == nil)

    let input = StrokeInput()
    let (keyboard, context) = try twoStrokeKeyboard(app: app, input: input)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    let runner = bindTwoStroke(app: app, keyboard: keyboard, approved: approved, input: input)
    defer { runner.stop() }
    try await verifyTwoStrokeKeys(
      context: context, input: input, routes: routes, remappedControl: remappedControl, approvedMenu: approvedMenu,
    )
  }

  private func twoStrokeApproval(
    approvedMenu: Bool,
  ) async throws -> (NSRunningApplication, ConfigurationDocument) {
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"g"},{"key":"d",\#
    "modifiers":["@"]},{"key":"g"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":"Close"},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Close"}}]}}
    """#
    let root = #"{"key":"w","modifiers":["^"]}"#
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let draft = try await imported([
      row("plain", root + #",{"key":"h"}"#, command: output, options: #""allowRepeat":false,"#),
      row(
        "held-modifier",
        root + #",{"key":"h","modifiers":["^"]}"#,
        command: output,
        options: #""allowRepeat":false,"#,
      ),
      row("menu-sibling", root + #",{"key":"w"}"#, command: menu, options: #""allowRepeat":false,"#),
      row("standalone", #"{"key":"z","modifiers":["@"]}"#),
      row("sibling-standalone", #"{"key":"w"}"#),
    ], bundle: bundle)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let increment = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
      if !approvedMenu { $0.configurations[0].groups[0].workflows[2].importedKeyboardRoute = nil }
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: increment.document).document
    return (app, approved)
  }

  @MainActor private final class StrokeInput {
    var addControl = false
    var delivered: [ServiceRunner.Action] = []
    func waitForActions(_ count: Int) async throws {
      let deadline = ContinuousClock.now + .seconds(1)
      while delivered.count < count, ContinuousClock.now < deadline { await Task.yield() }
      try #require(delivered.count == count)
    }
  }

  private func twoStrokeKeyboard(
    app: NSRunningApplication,
    input: StrokeInput,
  ) throws -> (KeyboardActivation, MachPortSystem.EventTap.Context) {
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }),
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { event in
      if input.addControl, let flags = ModifierRemapInput.control.replacingPressedState(
        in: event.event.flags, with: true,
      ) {
        event.event.flags = flags
      }
      return true
    }, onDisruption: { _ in })
    return try (keyboard, #require(tap))
  }

  private func bindTwoStroke(
    app: NSRunningApplication,
    keyboard: KeyboardActivation,
    approved: ConfigurationDocument,
    input: StrokeInput,
  ) -> ServiceRunner {
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { input.delivered.append($0) },
      openEditor: {},
    )
    runner.loadConfiguration(approved)
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, pid in
        do {
          #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
        } catch { Issue.record(error) }
      }, runMatchedMenu: { id, target in
        #expect(target == app)
        do {
          #expect(try await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
            matchedApplication: target,
          ) == .succeeded)
        } catch { Issue.record(error) }
      },
    )
    return runner
  }

  private func verifyTwoStrokeKeys(
    context: MachPortSystem.EventTap.Context,
    input: StrokeInput,
    routes: [String: ConfigurationFile.ImportedKeyboardRoute],
    remappedControl: Bool,
    approvedMenu: Bool,
  ) async throws {
    let plain = try #require(routes["plain"])
    func send(_ signature: KeyboardTriggers.Signature, repeat isRepeat: Bool = false) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: signature.keyCode, keyDown: true))
      event.flags = CGEventFlags(rawValue: signature.flags)
      input.addControl = remappedControl && event.flags.contains(.maskControl)
      defer { input.addControl = false }
      if input.addControl {
        event.flags = try #require(ModifierRemapInput.control.replacingPressedState(in: event.flags, with: false))
      }
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      let consumed = context.deliver(type: .keyDown, event: event) == nil
      if isRepeat {
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(context.deliver(type: .keyDown, event: event) == nil)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      }
      event.type = .keyUp
      _ = context.deliver(type: .keyUp, event: event)
      return consumed
    }
    let rootKey = plain.keys[0].signature
    #expect(try send(rootKey))
    #expect(try send(#require(routes["sibling-standalone"]).keys[0].signature, repeat: approvedMenu))
    if approvedMenu {
      try await input.waitForActions(1)
      guard case let .originalMenuBar(command) = input.delivered.removeFirst() else {
        Issue.record("Expected one captured-app menu action")
        return
      }

      #expect(command.tokens == [.menuItem(name: "File"), .menuItem(name: "Close")])
      await Task.yield()
    }
    #expect(try send(rootKey))
    #expect(try send(#require(routes["standalone"]).keys[0].signature))
    try await input.waitForActions(1)
    guard case .originalApplication = input.delivered[0] else {
      Issue.record("Genuine miss did not retry the standalone shortcut")
      return
    }

    for (index, id) in ["plain", "held-modifier"].enumerated() {
      let route = try #require(routes[id])
      try await Task.sleep(for: .milliseconds(25))
      #expect(try send(rootKey))
      #expect(try send(route.keys[1].signature, repeat: true))
      try await input.waitForActions(index + 2)
      if case let .keyboardSequence(sequence) = input.delivered[index + 1] {
        #expect(sequence == route.generatedKeyboardSequence)
      } else { Issue.record("Available leaf did not dispatch the saved key pairs") }
    }
  }
}
