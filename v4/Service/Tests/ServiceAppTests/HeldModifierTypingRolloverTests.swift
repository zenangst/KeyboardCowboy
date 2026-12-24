#if DEBUG
import AppKit
import Carbon
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
extension HeldDesktopTests {
  enum RolloverOrder: CaseIterable {
    case aBeforeSDown, aBeforeSUp, sBeforeAUp
  }

  @Test(arguments: [false, true], RolloverOrder.allCases)
  func `W A S under the hold deadline delivers both typed letters`(
    releaseWBeforeRoll: Bool,
    releaseOrder: RolloverOrder,
  ) throws {
    let input = try DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    defer { keyboard.stop(); runtime.stop() }
    try runtime.installDualRoleRules(typingRolloverRules())
    let tap = try #require(input.context)

    #expect(try input.edge(tap, kVK_ANSI_W, true) != nil)
    if releaseWBeforeRoll { #expect(try input.edge(tap, kVK_ANSI_W, false) != nil) }
    #expect(try input.edge(tap, kVK_ANSI_A, true) == nil)
    #expect(try input.edge(tap, kVK_ANSI_A, true, repeat: true) == nil)
    if releaseOrder == .aBeforeSDown { #expect(try input.edge(tap, kVK_ANSI_A, false) == nil) }
    #expect(try input.edge(tap, kVK_ANSI_S, true) == nil)

    if releaseOrder == .aBeforeSUp {
      #expect(try input.edge(tap, kVK_ANSI_A, false) == nil)
      #expect(try input.edge(tap, kVK_ANSI_S, false) == nil)
    } else if releaseOrder == .sBeforeAUp {
      #expect(try input.edge(tap, kVK_ANSI_S, false) == nil)
      #expect(try input.edge(tap, kVK_ANSI_A, false) == nil)
    } else {
      #expect(try input.edge(tap, kVK_ANSI_S, false) == nil)
    }
    if !releaseWBeforeRoll { #expect(try input.edge(tap, kVK_ANSI_W, false) != nil) }

    #expect(
      input.posted.map(\.keyCode) == [
        UInt16(kVK_ANSI_A), UInt16(kVK_ANSI_A), UInt16(kVK_ANSI_S), UInt16(kVK_ANSI_S),
      ],
    )
    #expect(input.posted.map(\.type) == [.keyDown, .keyUp, .keyDown, .keyUp])
  }

  @Test
  func `A past its hold deadline produces its configured Control hold, not a lost tap`() throws {
    let input = try DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    defer { keyboard.stop(); runtime.stop() }
    try runtime.installDualRoleRules(typingRolloverRules())
    let tap = try #require(input.context)

    #expect(try input.edge(tap, kVK_ANSI_A, true) == nil)
    runtime.multiTimer?.cancel()
    runtime.multiTimer = nil
    let deadline = try #require(runtime.multiInput.holdDeadlines[UInt16(kVK_ANSI_A)])
    try runtime.sendMulti(runtime.multiInput.advance(to: deadline + .milliseconds(1)))
    #expect(try input.edge(tap, kVK_ANSI_A, false) == nil)

    #expect(input.posted.map(\.keyCode) == [UInt16(kVK_Control), UInt16(kVK_Control)])
    #expect(input.posted.map(\.type.rawValue) == [CGEventType.flagsChanged.rawValue, CGEventType.flagsChanged.rawValue])
    #expect(!input.posted.contains { $0.keyCode == UInt16(kVK_ANSI_A) })
  }

  private func typingRolloverRules() -> [ModifierRemapping.Rule] {
    let directional = [kVK_ANSI_H, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L].map { key in
      ModifierRemapping.Document.DualRoleRule.ShortcutOverride(
        keyCode: UInt16(key), outputKeyCode: UInt16(key), modifiers: [.function],
      )
    }
    let spaces = [kVK_ANSI_H, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L].enumerated().map { index, key in
      ModifierRemapping.Document.DualRoleRule.ShortcutOverride(
        keyCode: UInt16(key),
        outputKeyCode: UInt16(
          [kVK_ANSI_Semicolon, kVK_ANSI_Quote, kVK_ANSI_Semicolon, kVK_ANSI_Quote][index],
        ),
        modifiers: [.function],
      )
    }
    return [
      ModifierRemapping.Rule(
        source: .keyCode(UInt16(kVK_ANSI_A)), tapKeyCode: UInt16(kVK_ANSI_A), holdModifier: .leftControl,
        holdDuration: .milliseconds(100), shortcutOverrides: directional,
      ),
      ModifierRemapping.Rule(
        source: .keyCode(UInt16(kVK_ANSI_S)), tapKeyCode: UInt16(kVK_ANSI_S), holdModifier: .function,
        holdDuration: .milliseconds(100), shortcutOverrides: spaces,
      ),
    ].compactMap { $0 }
  }
}
#endif
