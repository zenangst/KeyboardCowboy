#if DEBUG
import Carbon
import CoreGraphics
import Dispatch
import Foundation
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
struct TypingProtectionTests {
  @Test(arguments: [130, 200, 300] as [UInt64])
  func `isolated W produces one tap after the hold deadline`(dwell: UInt64) async throws {
    let fixture = try Fixture(wModifier: .function)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    let deadline = try #require(fixture.runtime.multiInput.holdDeadlines[UInt16(kVK_ANSI_W)])
    let release = deadline + .milliseconds(Int64(dwell) - 125)
    try await fixture.runtime.clock.sleep(until: fixture.runtime.epoch.advanced(by: release))
    #expect(fixture.input.posted.isEmpty)
    #expect(try fixture.edge(kVK_ANSI_W, at: dwell, down: false) == nil)
    #expect(fixture.input.posted.map(\.keyCode) == [UInt16(kVK_ANSI_W), UInt16(kVK_ANSI_W)])
    #expect(fixture.input.posted.map(\.type) == [.keyDown, .keyUp])
    #expect(fixture.input.posted.last?.flags.contains(.maskSecondaryFn) == false)
  }

  @Test(arguments: [false, true])
  func `the same short physical release taps before or after the timer could run`(delayed: Bool) async throws {
    let fixture = try Fixture(wModifier: .function)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    let deadline = try #require(fixture.runtime.multiInput.holdDeadlines[UInt16(kVK_ANSI_W)])
    let delivery = deadline + .milliseconds(delayed ? 15 : -5)
    try await fixture.runtime.clock.sleep(until: fixture.runtime.epoch.advanced(by: delivery))
    #expect(try fixture.edge(kVK_ANSI_W, at: 115, down: false) == nil)
    #expect(fixture.input.posted.map(\.keyCode) == [UInt16(kVK_ANSI_W), UInt16(kVK_ANSI_W)])
    #expect(fixture.input.posted.map(\.type) == [.keyDown, .keyUp])
  }

  @Test(arguments: [115, 130] as [UInt64])
  func `an isolated W released before its delayed timer produces a tap`(dwell: UInt64) throws {
    let fixture = try Fixture(wModifier: .function)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    try fixture.waitPastWDeadline()
    #expect(try fixture.edge(kVK_ANSI_W, at: dwell, down: false) == nil)
    #expect(fixture.runtime.multiTimer == nil)
    #expect(fixture.input.posted.map(\.keyCode) == [UInt16(kVK_ANSI_W), UInt16(kVK_ANSI_W)])
    #expect(fixture.input.posted.map(\.type) == [.keyDown, .keyUp])
  }

  @Test(arguments: [false, true])
  func `a physically predeadline A rolls W into text regardless of callback delivery`(delayed: Bool) async throws {
    let fixture = try Fixture(wModifier: .function)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    let deadline = try #require(fixture.runtime.multiInput.holdDeadlines[UInt16(kVK_ANSI_W)])
    let delivery = deadline + .milliseconds(delayed ? 10 : -5)
    try await fixture.runtime.clock.sleep(until: fixture.runtime.epoch.advanced(by: delivery))
    let down = try #require(try fixture.edge(kVK_ANSI_A, at: 115))
    #expect(!down.flags.contains(.maskSecondaryFn))
    #expect(try fixture.edge(kVK_ANSI_W, at: 130, down: false) == nil)
    #expect(try fixture.edge(kVK_ANSI_A, at: 131, down: false) != nil)
    #expect(fixture.input.posted.map(\.keyCode) == [UInt16(kVK_ANSI_W), UInt16(kVK_ANSI_W)])
  }

  @Test
  func `was flushes W before A and keeps the physical A and S pairs`() throws {
    let fixture = try Fixture()
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    #expect(try fixture.edge(kVK_ANSI_A, at: 90) != nil)
    #expect(fixture.input.posted.map(\.keyCode) == [UInt16(kVK_ANSI_W), UInt16(kVK_ANSI_W)])
    #expect(fixture.input.posted.map(\.type) == [.keyDown, .keyUp])
    #expect(try fixture.edge(kVK_ANSI_W, at: 95, repeating: true) == nil)
    #expect(try fixture.edge(kVK_ANSI_W, at: 100, down: false) == nil)
    #expect(try fixture.edge(kVK_ANSI_S, at: 170) != nil)
    #expect(try fixture.edge(kVK_ANSI_A, at: 220, down: false) != nil) // 130 ms dwell.

    for time: UInt64 in [245, 310, 375, 440] {
      let repeated = try #require(try fixture.edge(kVK_ANSI_S, at: time, repeating: true))
      #expect(repeated.getIntegerValueField(.keyboardEventAutorepeat) == 1)
    }
    #expect(try fixture.edge(kVK_ANSI_S, at: 450, down: false) != nil)
    #expect(fixture.runtime.multiInput.holdDeadlines.isEmpty)
    #expect(fixture.input.posted.count == 2)

    #expect(try fixture.edge(kVK_ANSI_A, at: 451) == nil)
    let deadline = try #require(fixture.runtime.multiInput.holdDeadlines[UInt16(kVK_ANSI_A)])
    try fixture.runtime.sendMulti(fixture.runtime.multiInput.advance(to: deadline))
    #expect(try fixture.edge(kVK_ANSI_A, at: 581, down: false) == nil)
    #expect(fixture.input.posted.suffix(2).map(\.keyCode) == [UInt16(kVK_Control), UInt16(kVK_Control)])
    #expect(fixture.input.posted.suffix(2).map(\.type) == [.flagsChanged, .flagsChanged])
  }

  @Test
  func `an overdue W hold is posted before A is classified`() throws {
    let fixture = try Fixture(wModifier: .function)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    // Keep the main actor busy across the deadline so only the next key can mature W.
    Thread.sleep(forTimeInterval: 0.130)
    let down = try #require(try fixture.edge(kVK_ANSI_A, at: 130))
    #expect(down.flags.contains(.maskSecondaryFn))
    #expect(fixture.input.posted.map(\.keyCode) == [UInt16(kVK_Function)])
    #expect(fixture.input.posted.first?.flags.contains(.maskSecondaryFn) == true)
    #expect(try fixture.edge(kVK_ANSI_A, at: 131, down: false)?.flags.contains(.maskSecondaryFn) == true)
    #expect(try fixture.edge(kVK_ANSI_W, at: 132, down: false) == nil)
    #expect(try fixture.edge(kVK_ANSI_S, at: 151) == nil)
  }

  @Test(arguments: [kVK_Space, kVK_ANSI_1, kVK_ANSI_Comma, kVK_ANSI_Keypad1])
  func `printable nonletters count toward cadence but retain their own tap hold remap`(key: Int) throws {
    let fixture = try Fixture(extraSource: key)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_Q, at: 0) != nil)
    #expect(try fixture.edge(key, at: 100) == nil)
    #expect(try fixture.edge(key, at: 125, down: false) == nil)
    #expect(fixture.input.posted.map(\.keyCode) == [UInt16(key), UInt16(key)])
    #expect(try fixture.edge(kVK_ANSI_A, at: 270) != nil)
  }

  @Test(arguments: [false, true])
  func `changing only the preference preserves pending taps and active holds`(mature: Bool) throws {
    let fixture = try Fixture()
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_A, at: 0) == nil)
    let deadline = try #require(fixture.runtime.multiInput.holdDeadlines[UInt16(kVK_ANSI_A)])
    if mature { try fixture.runtime.sendMulti(fixture.runtime.multiInput.advance(to: deadline)) }
    let before = fixture.input.posted
    try fixture.runtime.installDualRoleRules(fixture.runtime.multiInput.session.rules, typingProtectionEnabled: false)
    #expect(fixture.input.posted == before)
    #expect(fixture.runtime.multiInput.holdDeadlines[UInt16(kVK_ANSI_A)] == (mature ? nil : deadline))
    #expect(try fixture.edge(kVK_ANSI_A, at: 30, down: false) == nil)
    let key = UInt16(mature ? kVK_Control : kVK_ANSI_A)
    #expect(fixture.input.posted.map(\.keyCode) == [key, key])
  }

  @Test(arguments: [false, true])
  func `Space and an ordinary key start a streak only when enabled`(enabled: Bool) throws {
    let fixture = try Fixture(enabled: enabled)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_Space, at: 0) != nil)
    #expect(try fixture.edge(kVK_Space, at: 50, down: false) != nil)
    #expect(try fixture.edge(kVK_ANSI_Q, at: 150) != nil)
    #expect(try fixture.edge(kVK_ANSI_Q, at: 200, down: false) != nil)
    #expect(try (fixture.edge(kVK_ANSI_W, at: 349) != nil) == enabled)
    #expect(try (fixture.edge(kVK_ANSI_W, at: 350, down: false) != nil) == enabled)
    #expect(try fixture.edge(kVK_ANSI_A, at: 600) == nil)
  }

  enum ExcludedEdge: CaseIterable {
    case command, control, option, shift, function, synthetic, repeatDown, enter, f20
  }

  @Test(arguments: ExcludedEdge.allCases)
  func `shortcut, nonprinting, repeat, and synthetic edges cannot seed a streak`(edge: ExcludedEdge) throws {
    let fixture = try Fixture()
    defer { fixture.stop() }

    let code = switch edge {
    case .enter: kVK_Return
    case .f20: kVK_F20
    default: kVK_ANSI_Q
    }
    let flags: CGEventFlags = switch edge {
    case .command: .maskCommand
    case .control: .maskControl
    case .option: .maskAlternate
    case .shift: .maskShift
    case .function: .maskSecondaryFn
    default: []
    }
    #expect(try fixture.edge(
      code, at: 0, repeating: edge == .repeatDown, flags: flags, source: edge == .synthetic ? 123 : 0,
    ) != nil)
    #expect(try fixture.edge(kVK_ANSI_S, at: 50) == nil)
  }

  @Test
  func `focus cancellation clears cadence without taking ownership of an already forwarded pair`() throws {
    let fixture = try Fixture()
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_Space, at: 0) != nil)
    #expect(try fixture.edge(kVK_ANSI_A, at: 100) != nil)
    fixture.runtime.focusChanged(to: nil)
    #expect(try fixture.edge(kVK_ANSI_A, at: 110, repeating: true) != nil)
    #expect(try fixture.edge(kVK_ANSI_A, at: 115, down: false) != nil)
    #expect(try fixture.edge(kVK_ANSI_S, at: 120) == nil)
  }

  @Test
  func `secure input drains a suppressed source without tracking new typing`() throws {
    let fixture = try Fixture()
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    fixture.input.secure = true
    #expect(try fixture.edge(kVK_ANSI_A, at: 100) != nil)
    #expect(try fixture.edge(kVK_ANSI_W, at: 110, down: false) == nil)
    #expect(try fixture.edge(kVK_ANSI_A, at: 115, down: false) != nil)
    fixture.input.secure = false
    #expect(try fixture.edge(kVK_ANSI_S, at: 120) == nil)
    #expect(fixture.input.posted.isEmpty)
  }

  @Test(arguments: [kVK_Tab, kVK_Escape])
  func `dedicated remaps still own their physical downs during a streak`(key: Int) throws {
    let fixture = try Fixture()
    defer { fixture.stop() }
    if key == kVK_Tab {
      var tab = ModifierRemapping.Document.WorkflowHold()
      tab.isEnabled = true
      fixture.runtime.applyWorkflowHold(tab)
    } else {
      var escape = ModifierRemapping.Document.legacyEscape
      escape.isEnabled = true
      try fixture.runtime.replace(with: escape.enabledRule)
    }

    #expect(try fixture.edge(kVK_Space, at: 10) != nil)
    #expect(try fixture.edge(kVK_ANSI_Q, at: 100) != nil)
    #expect(try fixture.edge(key, at: 130) == nil)
  }

  @Test
  func `runtime reload applies the saved typing protection preference`() async throws {
    let fixture = try Fixture(enabled: false)
    defer { fixture.stop() }
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    var document = ModifierRemapping.Document(dualRoleRules: [
      .init(
        isEnabled: true, sourceKeyCode: UInt16(kVK_ANSI_A), tapKeyCode: UInt16(kVK_ANSI_A),
        holdModifier: .leftControl, holdMilliseconds: 125,
      ),
    ])

    for enabled in [true, false] {
      document.typingProtectionEnabled = enabled
      try JSONEncoder().encode(document).write(to: url, options: .atomic)
      await fixture.runtime.reload(from: url)
      #expect(fixture.runtime.multiInput.typingProtectionEnabled == enabled)
    }
  }
}

extension TypingProtectionTests {
  @MainActor struct Fixture {
    let input: HeldDesktopTests.DesktopInput
    let keyboard: KeyboardActivation
    let runtime: ModifierRemapRuntime
    let tap: MachPortSystem.EventTap.Context
    let started: UInt64

    init(
      enabled: Bool = true, wModifier: ModifierRemapping.Modifier = .leftOption,
      extraSource: Int? = nil, wTapCode: Int = kVK_ANSI_W, history: UInt64 = 0,
    ) throws {
      input = try HeldDesktopTests.DesktopInput()
      keyboard = input.makeKeyboard()
      runtime = input.makeRuntime(keyboard)
      var sources = [(kVK_ANSI_W, wModifier), (kVK_ANSI_A, .leftControl), (kVK_ANSI_S, .function)]
      if let extraSource { sources.append((extraSource, .leftOption)) }
      let overrides = [kVK_ANSI_H, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L].map {
        ModifierRemapping.Document.DualRoleRule.ShortcutOverride(
          keyCode: UInt16($0), outputKeyCode: UInt16($0), modifiers: [.function],
        )
      }
      let rules = try sources.map { key, modifier in
        try #require(ModifierRemapping.Rule(
          source: .keyCode(UInt16(key)), tapKeyCode: UInt16(key == kVK_ANSI_W ? wTapCode : key), holdModifier: modifier,
          holdDuration: .milliseconds(125), shortcutOverrides: key == kVK_ANSI_W ? overrides : [],
        ))
      }
      try runtime.installDualRoleRules(rules, typingProtectionEnabled: enabled)
      tap = try #require(input.context)
      started = DispatchTime.now().uptimeNanoseconds - history * 1_000_000
    }

    func waitPastWDeadline() throws {
      let deadline = try #require(runtime.multiInput.holdDeadlines[UInt16(kVK_ANSI_W)])
      // The timer can't run while this synchronous test owns the main actor.
      while runtime.epoch.duration(to: runtime.clock.now) < deadline + .milliseconds(10) {
        Thread.sleep(forTimeInterval: 0.005)
      }
    }

    func edge(
      _ code: Int, at milliseconds: UInt64, down: Bool = true,
      repeating: Bool = false, flags: CGEventFlags = [], source: Int64 = 0, type: CGEventType? = nil,
    ) throws -> CGEvent? {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: down))
      event.flags = flags.union(.maskNonCoalesced)
      if let type { event.type = type }
      event.timestamp = started + milliseconds * 1_000_000
      event.setIntegerValueField(.eventSourceUnixProcessID, value: source)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      return tap.deliver(type: event.type, event: event)
    }

    func stop() {
      keyboard.stop()
      runtime.stop()
    }
  }
}
#endif
