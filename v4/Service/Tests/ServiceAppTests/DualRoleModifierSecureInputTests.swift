import Carbon
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
struct DualRoleModifierSecureInputTests {
  @Test(arguments: [false, true])
  func `legacy Escape hold refuses output while injected secure input is active`(alreadyHeld: Bool) throws {
    let input = try HeldDesktopTests.DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    let rule = try #require(ModifierRemapping.Rule(
      source: .escape, tapKeyCode: UInt16(kVK_Escape), holdModifier: .leftControl,
      holdDuration: .milliseconds(150),
    ))
    if alreadyHeld { input.held.insert(UInt16(kVK_Escape)) }
    try runtime.replace(with: rule)
    defer { keyboard.stop(); runtime.stop() }
    let tap = try #require(input.context)

    if alreadyHeld {
      #expect(try input.edge(tap, kVK_Escape, true) != nil)
      #expect(try input.edge(tap, kVK_Escape, false) != nil)
    }
    #expect(try input.edge(tap, kVK_Escape, true) == nil)
    input.secure = true
    runtime.timer?.cancel()
    runtime.timer = nil
    #expect(throws: ModifierRemapRuntime.PostFailure.self) {
      try runtime.send(runtime.input.session.advance(
        to: runtime.epoch.duration(to: runtime.clock.now) + .milliseconds(150),
      ))
    }
    #expect(input.posted.isEmpty)
  }
}
