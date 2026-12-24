import AppKit
import Carbon
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
struct DualRoleModifierForwardingTests {
  @Test
  func `A hold forwards control flags through directional key pairs and releases cleanly`() throws {
    let input = try HeldDesktopTests.DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    let a = UInt16(kVK_ANSI_A)
    let command: CGEventFlags = [.maskNonCoalesced, .maskCommand]
    let rule = try #require(ModifierRemapping.Rule(
      source: .keyCode(a), tapKeyCode: a, holdModifier: .leftControl, holdDuration: .milliseconds(150),
    ))
    try runtime.installDualRoleRules([rule])
    defer { keyboard.stop(); runtime.stop() }
    let tap = try #require(input.context)

    #expect(try input.edge(tap, kVK_ANSI_A, true, flags: command) == nil)
    #expect(runtime.multiInput.isActive && !runtime.multiInput.holdDeadlines.isEmpty)
    runtime.multiTimer?.cancel()
    runtime.multiTimer = nil
    try runtime.sendMulti(runtime.multiInput.advance(
      to: runtime.epoch.duration(to: runtime.clock.now) + .milliseconds(150),
    ))
    #expect(runtime.multiInput.holdDeadlines.isEmpty)
    #expect(input.posted.map(\.keyCode) == [UInt16(kVK_Control)])
    #expect(input.posted.first?.flags.contains(.maskControl) == true)
    #expect(input.posted.first?.flags.contains(.maskCommand) == true)

    for key in [kVK_ANSI_H, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L] {
      let down = try #require(try input.edge(tap, key, true, flags: command))
      let up = try #require(try input.edge(tap, key, false, flags: command))
      #expect(down.flags.contains(.maskControl) && down.flags.contains(.maskCommand))
      #expect(up.flags.contains(.maskControl) && up.flags.contains(.maskCommand))
    }

    let outOfOrderDown = try #require(try input.edge(tap, kVK_ANSI_H, true, flags: command))
    #expect(try input.edge(tap, kVK_ANSI_A, false, flags: command) == nil)
    let outOfOrderUp = try #require(try input.edge(tap, kVK_ANSI_H, false, flags: command))
    #expect(outOfOrderDown.flags.contains(.maskControl))
    #expect(!outOfOrderUp.flags.contains(.maskControl) && outOfOrderUp.flags.contains(.maskCommand))
    let afterRelease = try #require(try input.edge(tap, kVK_ANSI_E, true, flags: command))
    #expect(!afterRelease.flags.contains(.maskControl) && afterRelease.flags.contains(.maskCommand))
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
    let up = try #require(try input.edge(tap, kVK_ANSI_H, false, flags: command))
    #expect(!up.flags.contains(.maskControl) && up.flags.contains(.maskCommand))
    let afterRelease = try #require(try input.edge(tap, kVK_ANSI_E, true, flags: command))
    #expect(!afterRelease.flags.contains(.maskControl) && afterRelease.flags.contains(.maskCommand))
  }
}
