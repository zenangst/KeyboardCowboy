import AppKit
import Carbon
@testable import Configuration
import IOKit.hidsystem
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
struct DualRoleModifierShortcutPreflightTests {
  enum CommandSource: CaseIterable { case left, right, synthetic }

  @Test
  func `scoped imported S shortcut bypasses only its dual-role source`() async throws {
    let input = try HeldDesktopTests.DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    defer { keyboard.stop(); runtime.stop() }
    let bundle = try #require(input.app.bundleIdentifier)
    let document = try await importedSidebarDocument(bundle: bundle)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let route = try #require(document.file?.approvedImportedKeyboardRoutes(layout: layout)["sidebar"])
    var matched: [String] = []
    keyboard.replace(
      from: document, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
      run: { _, _ in },
      runMatchedMenu: { id, _ in matched.append(id) },
    )
    var probe = try #require(keyboard.importedSession)
    let signature = try #require(route.keys.first?.signature)
    #expect(probe.keyDown(signature, isRepeat: false, bundle: bundle).match == .exact("sidebar"))
    let rule = try #require(ModifierRemapping.Rule(
      source: .keyCode(UInt16(kVK_ANSI_S)), tapKeyCode: UInt16(kVK_ANSI_S),
      holdModifier: .function, holdDuration: .milliseconds(125),
    ))
    try runtime.installDualRoleRules([rule])
    let tap = try #require(input.context)
    let flags = CGEventFlags(rawValue: signature.flags)

    #expect(try input.edge(tap, kVK_ANSI_S, true, flags: flags) == nil)
    await waitForMatches({ matched }, count: 1)
    #expect(matched == ["sidebar"])
    #expect(try input.edge(tap, kVK_ANSI_S, false, flags: flags) == nil)
    #expect(input.posted.isEmpty)

    input.app = input.other
    let wrongAppDown = try #require(try input.edge(tap, kVK_ANSI_S, true, flags: flags))
    let wrongAppUp = try #require(try input.edge(tap, kVK_ANSI_S, false, flags: flags))
    #expect(wrongAppDown.flags == flags && wrongAppUp.flags == flags)
    #expect(matched == ["sidebar"])
    #expect(input.posted.isEmpty)
  }

  @Test(arguments: CommandSource.allCases)
  func `Command A forwards paired original edges without starting its hold`(source: CommandSource) throws {
    let input = try HeldDesktopTests.DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    let rule = try #require(ModifierRemapping.Rule(
      source: .keyCode(UInt16(kVK_ANSI_A)), tapKeyCode: UInt16(kVK_ANSI_A),
      holdModifier: .leftControl, holdDuration: .milliseconds(125),
    ))
    try runtime.installDualRoleRules([rule])
    defer { keyboard.stop(); runtime.stop() }
    let tap = try #require(input.context)
    let commandFlag: CGEventFlags = switch source {
    case .left: .init(rawValue: UInt64(NX_DEVICELCMDKEYMASK))
    case .right: .init(rawValue: UInt64(NX_DEVICERCMDKEYMASK))
    case .synthetic: []
    }
    let command: CGEventFlags = [.maskNonCoalesced, .maskCommand, commandFlag]

    let down = try #require(try input.edge(tap, kVK_ANSI_A, true, flags: command))
    #expect(down.flags == command)
    let repeatDown = try #require(try input.edge(tap, kVK_ANSI_A, true, repeat: true, flags: command))
    #expect(repeatDown.flags == command)
    #expect(try input.edge(tap, kVK_ANSI_A, false, flags: command)?.flags == command)
    #expect(input.posted.isEmpty)
    try matureMultiHold(runtime)
    #expect(input.posted.isEmpty)
    #expect(runtime.multiInput.holdDeadlines.isEmpty)

    let shiftedCommand = command.union(.maskShift)
    let shiftedDown = try #require(try input.edge(tap, kVK_ANSI_A, true, flags: shiftedCommand))
    #expect(shiftedDown.flags == shiftedCommand)
    let shiftedUp = try #require(try input.edge(tap, kVK_ANSI_A, false, flags: shiftedCommand))
    #expect(shiftedUp.flags == shiftedCommand)
    #expect(input.posted.isEmpty)

    let secondDown = try #require(try input.edge(tap, kVK_ANSI_A, true, flags: command))
    #expect(secondDown.flags == command)
    let releasedFlags = CGEventFlags.maskNonCoalesced
    let commandUp = try #require(CGEvent(
      keyboardEventSource: nil, virtualKey: UInt16(kVK_Command), keyDown: false,
    ))
    commandUp.type = .flagsChanged
    commandUp.flags = releasedFlags
    #expect(tap.deliver(type: .flagsChanged, event: commandUp)?.flags == releasedFlags)
    let secondUp = try #require(try input.edge(tap, kVK_ANSI_A, false, flags: releasedFlags))
    #expect(secondUp.flags == releasedFlags)
    #expect(input.posted.isEmpty)
    try matureMultiHold(runtime)
    #expect(input.posted.isEmpty)
    #expect(runtime.multiInput.holdDeadlines.isEmpty)
  }

  @Test
  func `Shift A S and W forward their original modified edges without taps`() throws {
    let input = try HeldDesktopTests.DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    let rules = try [
      ModifierRemapping.Rule(
        source: .keyCode(UInt16(kVK_ANSI_A)), tapKeyCode: UInt16(kVK_ANSI_A),
        holdModifier: .leftControl, holdDuration: .milliseconds(125),
      ),
      ModifierRemapping.Rule(
        source: .keyCode(UInt16(kVK_ANSI_S)), tapKeyCode: UInt16(kVK_ANSI_S),
        holdModifier: .function, holdDuration: .milliseconds(125),
      ),
      ModifierRemapping.Rule(
        source: .keyCode(UInt16(kVK_ANSI_W)), tapKeyCode: UInt16(kVK_ANSI_W),
        holdModifier: .function, holdDuration: .milliseconds(125),
      ),
    ].map { try #require($0) }
    try runtime.installDualRoleRules(rules)
    defer { keyboard.stop(); runtime.stop() }
    let tap = try #require(input.context)
    let shifted: CGEventFlags = [.maskNonCoalesced, .maskShift]

    for key in [kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_W] {
      let before = input.posted.count
      let down = try #require(try input.edge(tap, key, true, flags: shifted))
      let repeated = try #require(try input.edge(tap, key, true, repeat: true, flags: shifted))
      let up = try #require(try input.edge(tap, key, false, flags: shifted))
      #expect(down.flags == shifted && repeated.flags == shifted && up.flags == shifted)
      #expect(input.posted.count == before)
    }
    try matureMultiHold(runtime)
    #expect(input.posted.isEmpty)
    #expect(runtime.multiInput.holdDeadlines.isEmpty)
  }

  @Test
  func `Command S and W forward original edges without remap taps`() throws {
    let input = try HeldDesktopTests.DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    let rules = try [
      ModifierRemapping.Rule(
        source: .keyCode(UInt16(kVK_ANSI_S)), tapKeyCode: UInt16(kVK_ANSI_S),
        holdModifier: .function, holdDuration: .milliseconds(125),
      ),
      ModifierRemapping.Rule(
        source: .keyCode(UInt16(kVK_ANSI_W)), tapKeyCode: UInt16(kVK_ANSI_W),
        holdModifier: .function, holdDuration: .milliseconds(125),
      ),
    ].map { try #require($0) }
    try runtime.installDualRoleRules(rules)
    defer { keyboard.stop(); runtime.stop() }
    let tap = try #require(input.context)
    let command: CGEventFlags = [.maskNonCoalesced, .maskCommand]

    for key in [kVK_ANSI_S, kVK_ANSI_W] {
      let down = try #require(try input.edge(tap, key, true, flags: command))
      let up = try #require(try input.edge(tap, key, false, flags: command))
      #expect(down.flags == command && up.flags == command)
    }
    try matureMultiHold(runtime)
    #expect(input.posted.isEmpty)
    #expect(runtime.multiInput.holdDeadlines.isEmpty)
  }

  @Test
  func `Command A keeps both source release orders paired`() throws {
    let input = try HeldDesktopTests.DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    let rule = try #require(ModifierRemapping.Rule(
      source: .keyCode(UInt16(kVK_ANSI_A)), tapKeyCode: UInt16(kVK_ANSI_A),
      holdModifier: .leftControl, holdDuration: .milliseconds(125),
    ))
    try runtime.installDualRoleRules([rule])
    defer { keyboard.stop(); runtime.stop() }
    let tap = try #require(input.context)
    let command: CGEventFlags = [.maskNonCoalesced, .maskCommand]
    let released: CGEventFlags = .maskNonCoalesced
    let commandUp = try #require(CGEvent(
      keyboardEventSource: nil, virtualKey: UInt16(kVK_Command), keyDown: false,
    ))
    commandUp.type = .flagsChanged
    commandUp.flags = released

    let keyFirstDown = try #require(try input.edge(tap, kVK_ANSI_A, true, flags: command))
    let keyFirstUp = try #require(try input.edge(tap, kVK_ANSI_A, false, flags: command))
    #expect(keyFirstDown.flags == command && keyFirstUp.flags == command)
    #expect(tap.deliver(type: .flagsChanged, event: commandUp)?.flags == released)

    let commandFirstDown = try #require(try input.edge(tap, kVK_ANSI_A, true, flags: command))
    #expect(commandFirstDown.flags == command)
    #expect(tap.deliver(type: .flagsChanged, event: commandUp)?.flags == released)
    let commandFirstUp = try #require(try input.edge(tap, kVK_ANSI_A, false, flags: released))
    #expect(commandFirstUp.flags == released)
    try matureMultiHold(runtime)
    #expect(input.posted.isEmpty)
    #expect(runtime.multiInput.holdDeadlines.isEmpty)
  }

  private func importedSidebarDocument(bundle: String) async throws -> ConfigurationDocument {
    let source = #"""
    [{"id":"config","name":"Config","groups":[{"id":"rex","name":"Rex",
      "rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"workflows":[
        {"id":"sidebar","name":"Toggle Sidebar","commands":[{"menuBarCommand":{
          "meta":{"id":"menu","name":"","enabled":true},
          "tokens":[{"menuItem":{"name":"View"}},{"menuItems":{"name":"Show Sidebar","fallbackName":"Hide Sidebar"}}]
        }}],"trigger":{"keyboardShortcuts":{"allowRepeat":false,
          "shortcuts":[{"key":"s","modifiers":["^","~","@"]}]}}}
      ]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    try file.importOriginalKeyboardTriggers(
      in: "rex", layout: KeyCodeSystem.Layout.LegacyShortcutLookup.current(),
    )
    return try await ConfigurationWriter.prepareActivationApproval(
      in: ConfigurationReader.parse(file.encoded()),
    )
    .document
  }

  private func matureMultiHold(_ runtime: ModifierRemapRuntime) throws {
    runtime.multiTimer?.cancel()
    runtime.multiTimer = nil
    try runtime.sendMulti(runtime.multiInput.advance(
      to: runtime.epoch.duration(to: runtime.clock.now) + .milliseconds(125),
    ))
  }

  private func waitForMatches(_ matches: () -> [String], count: Int) async {
    let deadline = ContinuousClock.now + .milliseconds(100)
    while matches().count < count, ContinuousClock.now < deadline { await Task.yield() }
  }
}
