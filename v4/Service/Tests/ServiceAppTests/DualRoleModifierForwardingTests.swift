import AppKit
import Carbon
@testable import Configuration
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
struct DualRoleModifierForwardingTests {
  enum ControlSource: CaseIterable { case physical, dualRoleA, legacyEscape }

  private func appScopedDocument(bundle: String) async throws -> ConfigurationDocument {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(#"""
    [{"id":"config","name":"Config","groups":[{"id":"rex","name":"Rex","workflows":[
      {"id":"sidebar","name":"Toggle Sidebar","commands":[{"builtInCommand":{
        "kind":{"repeatLastWorkflow":{}},"meta":{"id":"repeat","name":"Repeat","enabled":true}
      }}]}
    ]}]}]
    """#.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    file.schemaVersion = ConfigurationFile.nativeVersion
    file.requiresActivationReview = false
    file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(
      keyCode: UInt16(kVK_ANSI_S), modifiers: [.control, .option, .command], bundleIdentifier: bundle,
    )
    let commands = file.configurations[0].groups[0].workflows[0].commands
    file.configurations[0].groups[0].workflows.append(.init(
      id: "close", name: "Close", isEnabled: true, commands: commands,
      keyboardActivation: .init(keyCode: UInt16(kVK_ANSI_W), modifiers: [.command], bundleIdentifier: bundle),
    ))
    return try ConfigurationReader.parse(file.encoded())
  }

  private func shortcutOverrides() -> [ModifierRemapping.Document.DualRoleRule.ShortcutOverride] {
    [kVK_ANSI_H, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L].map {
      .init(keyCode: UInt16($0), outputKeyCode: UInt16($0), modifiers: [.function])
    }
  }

  private func matureMultiHold(_ runtime: ModifierRemapRuntime) throws {
    runtime.multiTimer?.cancel()
    runtime.multiTimer = nil
    try runtime.sendMulti(runtime.multiInput.advance(
      to: runtime.epoch.duration(to: runtime.clock.now) + .milliseconds(125),
    ))
  }

  private func waitForMatches(_ matches: () -> [String], count: Int) async {
    let deadline = ContinuousClock.now + .seconds(2)
    while matches().count < count, ContinuousClock.now < deadline { await Task.yield() }
  }

  private func assertUnmodifiedTap(
    _ code: Int, input: HeldDesktopTests.DesktopInput, tap: MachPortSystem.EventTap.Context,
  ) throws {
    #expect(try input.edge(tap, code, true) == nil)
    #expect(try input.edge(tap, code, false) == nil)
    #expect(input.posted.map(\.keyCode) == [UInt16(code), UInt16(code)])
    #expect(input.posted.map(\.type) == [.keyDown, .keyUp])
    input.posted.removeAll()
  }

  private func installAppRules(_ runtime: ModifierRemapRuntime) throws {
    let controlRule = try #require(ModifierRemapping.Rule(
      source: .keyCode(UInt16(kVK_ANSI_A)), tapKeyCode: UInt16(kVK_ANSI_A),
      holdModifier: .leftControl, holdDuration: .milliseconds(125),
    ))
    let functionSRule = try #require(ModifierRemapping.Rule(
      source: .keyCode(UInt16(kVK_ANSI_S)), tapKeyCode: UInt16(kVK_ANSI_S),
      holdModifier: .function, holdDuration: .milliseconds(125), shortcutOverrides: shortcutOverrides(),
    ))
    let functionWRule = try #require(ModifierRemapping.Rule(
      source: .keyCode(UInt16(kVK_ANSI_W)), tapKeyCode: UInt16(kVK_ANSI_W),
      holdModifier: .function, holdDuration: .milliseconds(125),
    ))
    try runtime.installDualRoleRules([controlRule, functionSRule, functionWRule])
  }

  @Test
  func `app-scoped modified S shortcut claims immediately while A supplies logical Control`() async throws {
    let input = try HeldDesktopTests.DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    let bundle = try #require(input.app.bundleIdentifier)
    let document = try await appScopedDocument(bundle: bundle)
    #expect(document.file?.requiresActivationReview == false)
    #expect(document.file?.keyboardActivations().map(\.workflowID) == ["sidebar", "close"])
    var matched: [String] = []
    keyboard.replace(
      from: document, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
      run: { id, _ in matched.append(id) },
    )
    #expect(keyboard.binding != nil)
    try installAppRules(runtime)
    defer { keyboard.stop(); runtime.stop() }
    let tap = try #require(input.context)
    #expect(try input.edge(tap, kVK_ANSI_A, true) == nil)
    try matureMultiHold(runtime)
    input.posted.removeAll()

    let modified: CGEventFlags = [.maskNonCoalesced, .maskAlternate, .maskCommand]
    let down = try #require(try input.edge(tap, kVK_ANSI_S, true, flags: modified))
    let shortcutFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
    #expect(down.flags.intersection(shortcutFlags) == shortcutFlags)
    await waitForMatches({ matched }, count: 1)
    #expect(matched == ["sidebar"])
    #expect(try input.edge(tap, kVK_ANSI_S, true, repeat: true, flags: modified) == nil)
    #expect(matched == ["sidebar"])
    #expect(try input.edge(tap, kVK_ANSI_S, false, flags: modified) == nil)
    #expect(input.posted.isEmpty)
    #expect(try input.edge(tap, kVK_ANSI_A, false) == nil)
    #expect(input.posted.map(\.keyCode) == [UInt16(kVK_Control)])
    #expect(input.posted.map(\.type) == [.flagsChanged])
    #expect(input.posted.first?.flags.contains(.maskControl) == false)
    input.posted.removeAll()

    let command: CGEventFlags = [.maskNonCoalesced, .maskCommand]
    let closeDown = try #require(try input.edge(tap, kVK_ANSI_W, true, flags: command))
    await waitForMatches({ matched }, count: 2)
    #expect(matched == ["sidebar", "close"])
    #expect(try input.edge(tap, kVK_ANSI_W, false, flags: command) == nil)
    #expect(closeDown.flags.contains(.maskCommand))
    #expect(!closeDown.flags.contains(.maskSecondaryFn))
    #expect(input.posted.isEmpty)

    try assertUnmodifiedTap(kVK_ANSI_A, input: input, tap: tap)
    try assertUnmodifiedTap(kVK_ANSI_S, input: input, tap: tap)
    try assertUnmodifiedTap(kVK_ANSI_W, input: input, tap: tap)
    #expect(matched == ["sidebar", "close"])
  }

  @Test(arguments: ControlSource.allCases)
  func `modified S application shortcut forwards without maturing its Fn hold`(controlSource: ControlSource) throws {
    let input = try HeldDesktopTests.DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    let sKey = UInt16(kVK_ANSI_S)
    let modifiers: CGEventFlags = [.maskNonCoalesced, .maskControl, .maskAlternate, .maskCommand]
    let sRule = try #require(ModifierRemapping.Rule(
      source: .keyCode(sKey), tapKeyCode: sKey, holdModifier: .function, holdDuration: .milliseconds(125),
      shortcutOverrides: shortcutOverrides(),
    ))
    try runtime.installDualRoleRules([sRule])
    defer { keyboard.stop(); runtime.stop() }
    let tap = try #require(input.context)

    let incomingFlags: CGEventFlags
    if controlSource == .legacyEscape {
      let escapeRule = try #require(ModifierRemapping.Rule(
        source: .escape, tapKeyCode: UInt16(kVK_Escape), holdModifier: .leftControl,
        holdDuration: .milliseconds(125),
      ))
      try runtime.replace(with: escapeRule)
      #expect(try input.edge(tap, kVK_Escape, true) == nil)
      runtime.timer?.cancel()
      runtime.timer = nil
      try runtime.send(runtime.input.session.advance(
        to: runtime.epoch.duration(to: runtime.clock.now) + .milliseconds(125),
      ))
      incomingFlags = [.maskNonCoalesced, .maskAlternate, .maskCommand]
    } else if controlSource == .dualRoleA {
      let aRule = try #require(ModifierRemapping.Rule(
        source: .keyCode(UInt16(kVK_ANSI_A)), tapKeyCode: UInt16(kVK_ANSI_A),
        holdModifier: .leftControl, holdDuration: .milliseconds(125),
      ))
      try runtime.installDualRoleRules([aRule, sRule])
      #expect(try input.edge(tap, kVK_ANSI_A, true) == nil)
      try matureMultiHold(runtime)
      #expect(input.posted.map(\.keyCode) == [UInt16(kVK_Control)])
      input.posted.removeAll()
      incomingFlags = [.maskNonCoalesced, .maskAlternate, .maskCommand]
    } else {
      incomingFlags = modifiers
    }

    let postedBeforeShortcut = input.posted
    let down = try #require(try input.edge(tap, kVK_ANSI_S, true, flags: incomingFlags))
    let repeated = try #require(try input.edge(tap, kVK_ANSI_S, true, repeat: true, flags: incomingFlags))
    let up = try #require(try input.edge(tap, kVK_ANSI_S, false, flags: incomingFlags))
    let shortcutFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
    #expect([down, repeated, up].allSatisfy {
      $0.flags.intersection(shortcutFlags) == shortcutFlags && !$0.flags.contains(.maskSecondaryFn)
    })
    #expect(input.posted == postedBeforeShortcut)
  }

  @Test
  func `control A hold forwards flags through directional key pairs and releases cleanly`() throws {
    let input = try HeldDesktopTests.DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    let aKey = UInt16(kVK_ANSI_A)
    let option: CGEventFlags = [.maskNonCoalesced, .maskAlternate]
    let rule = try #require(ModifierRemapping.Rule(
      source: .keyCode(aKey), tapKeyCode: aKey, holdModifier: .leftControl, holdDuration: .milliseconds(150),
    ))
    try runtime.installDualRoleRules([rule])
    defer { keyboard.stop(); runtime.stop() }
    let tap = try #require(input.context)

    #expect(try input.edge(tap, kVK_ANSI_A, true, flags: option) == nil)
    #expect(runtime.multiInput.isActive && !runtime.multiInput.holdDeadlines.isEmpty)
    runtime.multiTimer?.cancel()
    runtime.multiTimer = nil
    try runtime.sendMulti(runtime.multiInput.advance(
      to: runtime.epoch.duration(to: runtime.clock.now) + .milliseconds(150),
    ))
    #expect(runtime.multiInput.holdDeadlines.isEmpty)
    #expect(input.posted.map(\.keyCode) == [UInt16(kVK_Control)])
    #expect(input.posted.first?.flags.contains(.maskControl) == true)
    #expect(input.posted.first?.flags.contains(.maskAlternate) == true)

    for key in [kVK_ANSI_H, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L] {
      let down = try #require(try input.edge(tap, key, true, flags: option))
      let keyUp = try #require(try input.edge(tap, key, false, flags: option))
      #expect(down.flags.contains(.maskControl) && down.flags.contains(.maskAlternate))
      #expect(keyUp.flags.contains(.maskControl) && keyUp.flags.contains(.maskAlternate))
    }

    let outOfOrderDown = try #require(try input.edge(tap, kVK_ANSI_H, true, flags: option))
    #expect(try input.edge(tap, kVK_ANSI_A, false, flags: option) == nil)
    let outOfOrderUp = try #require(try input.edge(tap, kVK_ANSI_H, false, flags: option))
    #expect(outOfOrderDown.flags.contains(.maskControl))
    #expect(!outOfOrderUp.flags.contains(.maskControl) && outOfOrderUp.flags.contains(.maskAlternate))
    let afterRelease = try #require(try input.edge(tap, kVK_ANSI_E, true, flags: option))
    #expect(!afterRelease.flags.contains(.maskControl) && afterRelease.flags.contains(.maskAlternate))
    #expect(input.posted.contains {
      $0.keyCode == UInt16(kVK_Control) && $0.flags.contains(.maskControl)
    })
    #expect(input.posted.contains {
      $0.keyCode == UInt16(kVK_Control) && !$0.flags.contains(.maskControl)
    })
  }

  @Test
  func `legacy Escape hold forwards the same modifier flags and preserves release order`() throws {
    let input = try HeldDesktopTests.DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    let command: CGEventFlags = [.maskNonCoalesced, .maskCommand]
    let rule = try #require(ModifierRemapping.Rule(
      source: .escape, tapKeyCode: UInt16(kVK_Escape), holdModifier: .leftControl,
      holdDuration: .milliseconds(150),
    ))
    try runtime.replace(with: rule)
    defer { keyboard.stop(); runtime.stop() }
    let tap = try #require(input.context)

    #expect(try input.edge(tap, kVK_Escape, true, flags: command) == nil)
    runtime.timer?.cancel()
    runtime.timer = nil
    try runtime.send(runtime.input.session.advance(
      to: runtime.epoch.duration(to: runtime.clock.now) + .milliseconds(150),
    ))

    let down = try #require(try input.edge(tap, kVK_ANSI_H, true, flags: command))
    #expect(down.flags.contains(.maskControl) && down.flags.contains(.maskCommand))
    #expect(try input.edge(tap, kVK_Escape, false, flags: command) == nil)
    let keyUp = try #require(try input.edge(tap, kVK_ANSI_H, false, flags: command))
    #expect(!keyUp.flags.contains(.maskControl) && keyUp.flags.contains(.maskCommand))
    let afterRelease = try #require(try input.edge(tap, kVK_ANSI_E, true, flags: command))
    #expect(!afterRelease.flags.contains(.maskControl) && afterRelease.flags.contains(.maskCommand))
  }
}
