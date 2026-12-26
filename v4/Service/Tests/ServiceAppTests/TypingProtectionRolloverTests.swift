#if DEBUG
import Carbon
import CoreGraphics
import KeyboardTriggers
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
extension TypingProtectionTests {
  @Test(arguments: [249, 250, 251] as [UInt64])
  func `one prior typing key protects at 250 ms but not 251 ms`(gap: UInt64) throws {
    let fixture = try Fixture(history: 1000)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_Q, at: 0) != nil)
    #expect(try fixture.edge(kVK_ANSI_Q, at: 20, down: false) != nil)
    let protected = gap <= 250
    #expect(try (fixture.edge(kVK_ANSI_W, at: gap) != nil) == protected)
    #expect(try (fixture.edge(kVK_ANSI_W, at: gap + 10, down: false) != nil) == protected)
    #expect(try fixture.edge(kVK_ANSI_A, at: gap + 250) != nil)
    #expect(try fixture.edge(kVK_ANSI_A, at: gap + 270, down: false) != nil)
    #expect(try fixture.edge(kVK_ANSI_S, at: gap + 501) == nil)
  }

  enum TypedWord: CaseIterable {
    case when, was, saw, repeated

    var keys: [Int] {
      switch self {
      case .when: [kVK_ANSI_W, kVK_ANSI_H, kVK_ANSI_E, kVK_ANSI_N]
      case .was: [kVK_ANSI_W, kVK_ANSI_A, kVK_ANSI_S]
      case .saw: [kVK_ANSI_S, kVK_ANSI_A, kVK_ANSI_W]
      case .repeated: [kVK_ANSI_W, kVK_ANSI_W, kVK_ANSI_W]
      }
    }
  }

  @Test(arguments: TypedWord.allCases, [90, 124] as [UInt64])
  func `after a pause, overlapping rolls preserve text down order`(word: TypedWord, firstGap: UInt64) throws {
    let fixture = try Fixture(wModifier: .function, history: 2000)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_Q, at: 0) != nil)
    #expect(try fixture.edge(kVK_ANSI_Q, at: 25, down: false) != nil)
    let keys = word.keys
    var typed: [UInt16] = []
    for (index, key) in keys.enumerated() {
      let at = index == 0 ? 500 : 500 + firstGap + UInt64(index - 1) * 90
      let posted = fixture.input.posted.count
      if word == .repeated, index > 0 {
        #expect(try (fixture.edge(key, at: at - 20, down: false) != nil) == (index > 1))
      }
      let down = try fixture.edge(key, at: at)
      typed += fixture.input.posted.dropFirst(posted).filter { $0.type == .keyDown }.map(\.keyCode)
      if let down {
        #expect(TypingProtection.isUnmodified(down.flags))
        typed.append(UInt16(down.getIntegerValueField(.keyboardEventKeycode)))
      }
      if word != .repeated, index > 0 {
        _ = try fixture.edge(keys[index - 1], at: at + 10, down: false)
      }
    }
    _ = try fixture.edge(try #require(keys.last), at: 900, down: false)
    #expect(typed == keys.map(UInt16.init))
    #expect(fixture.input.posted.allSatisfy { $0.type != .flagsChanged && TypingProtection.isUnmodified($0.flags) })
  }

  @Test(arguments: [kVK_ANSI_H, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_E])
  func `W still modifies deliberate chords after 125 ms`(key: Int) async throws {
    let fixture = try Fixture(wModifier: .function, history: 1000)
    defer { fixture.stop() }
    let chord = KeyboardTriggers.Signature(keyCode: UInt16(key), flags: CGEventFlags.maskSecondaryFn.rawValue)
    let matched = AsyncStream.makeStream(of: String.self)
    defer { matched.continuation.finish() }
    fixture.bind([.init(workflowID: "held", signature: chord)]) { id, _ in matched.continuation.yield(id) }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    #expect(try fixture.edge(key, at: 126) == nil)
    #expect(try fixture.edge(key, at: 127, down: false) == nil)
    #expect(try fixture.edge(kVK_ANSI_W, at: 130, down: false) == nil)
    await fixture.keyboard.pending?.value
    matched.continuation.finish()
    var matches = [String]()
    for await id in matched.stream { matches.append(id) }
    #expect(matches == ["held"])
    #expect(fixture.input.posted.map(\.keyCode) == [UInt16(kVK_Function), UInt16(kVK_Function)])
  }

  @Test
  func `W up drains Fn while an unrelated shortcut leader is still owned`() throws {
    let fixture = try Fixture(wModifier: .function, history: 1000)
    defer { fixture.stop() }
    let h = KeyboardTriggers.Signature(keyCode: UInt16(kVK_ANSI_H), flags: CGEventFlags.maskSecondaryFn.rawValue)
    let j = KeyboardTriggers.Signature(keyCode: UInt16(kVK_ANSI_J), flags: CGEventFlags.maskSecondaryFn.rawValue)
    fixture.bind([.init(workflowID: "leader", signature: h, continuation: [j], leaderKey: true)]) { _, _ in }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    #expect(try fixture.edge(kVK_ANSI_H, at: 130) == nil)
    #expect(fixture.keyboard.pressedLeader?.code == Int64(kVK_ANSI_H))
    #expect(try fixture.edge(kVK_ANSI_W, at: 140, down: false) == nil)
    #expect(!fixture.runtime.multiInput.forwardedFlags([]).contains(.maskSecondaryFn))
    #expect(fixture.input.posted.map(\.keyCode) == [UInt16(kVK_Function), UInt16(kVK_Function)])
  }

  @Test
  func `a delayed pointer chord still uses the letter modifier without replaying the letter`() throws {
    let fixture = try Fixture(wModifier: .leftControl, history: 1000)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                     wheel1: 1, wheel2: 0, wheel3: 0))
    wheel.timestamp = fixture.started + 130_000_000
    wheel.flags = .maskNonCoalesced
    wheel.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    let forwarded = try #require(fixture.tap.deliver(type: .scrollWheel, event: wheel))
    #expect(forwarded.flags.contains(.maskControl))
    #expect(try fixture.edge(kVK_ANSI_W, at: 150, down: false) == nil)
    #expect(fixture.input.posted.map(\.keyCode) == [UInt16(kVK_Control), UInt16(kVK_Control)])
  }

  @Test(arguments: [kVK_ANSI_A, kVK_ANSI_S])
  func `A and S still apply Control and Fn to arbitrary chords after a pause`(source: Int) throws {
    let fixture = try Fixture(history: 1000)
    defer { fixture.stop() }

    #expect(try fixture.edge(source, at: 0) == nil)
    let chord = try #require(try fixture.edge(kVK_ANSI_E, at: 126))
    let modifier: CGEventFlags = source == kVK_ANSI_A ? .maskControl : .maskSecondaryFn
    #expect(chord.flags.contains(modifier))
    #expect(try fixture.edge(source, at: 150, down: false) == nil)
    let code = UInt16(source == kVK_ANSI_A ? kVK_Control : kVK_Function)
    #expect(fixture.input.posted.map(\.keyCode) == [code, code])
  }

  @Test
  func `a previous key release and W autorepeat do not steal the configured tap or its original flags`() throws {
    let fixture = try Fixture(wModifier: .function, wTapCode: kVK_ANSI_V, history: 1000)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_Q, at: 0) != nil)
    #expect(try fixture.edge(kVK_ANSI_W, at: 300, flags: .maskAlphaShift) == nil)
    #expect(try fixture.edge(kVK_ANSI_Q, at: 450, down: false) != nil)
    #expect(try fixture.edge(kVK_ANSI_W, at: 470, repeating: true) == nil)
    #expect(try fixture.edge(kVK_ANSI_W, at: 500, down: false) == nil)
    #expect(fixture.input.posted.map(\.keyCode) == [UInt16(kVK_ANSI_V), UInt16(kVK_ANSI_V)])
    #expect(fixture.input.posted.map(\.type) == [.keyDown, .keyUp])
    #expect(fixture.input.posted.allSatisfy { $0.flags.contains(.maskAlphaShift) })
  }

  enum TapBoundary: CaseIterable {
    case flags, focus, keyboardCancellation, ruleReplacement, synthetic
  }

  @Test(arguments: TapBoundary.allCases)
  func `cancelled or synthetic presses never emit an idle tap`(boundary: TapBoundary) throws {
    let fixture = try Fixture(wModifier: .function, history: 1000)
    defer { fixture.stop() }

    #expect(try (fixture.edge(kVK_ANSI_W, at: 0, source: boundary == .synthetic ? 123 : 0) != nil)
      == (boundary == .synthetic))
    switch boundary {
    case .flags:
      #expect(try fixture.edge(kVK_Command, at: 60, flags: .maskCommand, type: .flagsChanged) != nil)
      #expect(try fixture.edge(kVK_Command, at: 80, down: false, type: .flagsChanged) != nil)
    case .focus:
      fixture.runtime.focusChanged(to: nil)
    case .keyboardCancellation:
      fixture.keyboard.invalidateHold?()
    case .ruleReplacement:
      let remaining = fixture.runtime.multiInput.session.rules.filter { $0.source.keyCode != kVK_ANSI_W }
      try fixture.runtime.installDualRoleRules(remaining, typingProtectionEnabled: true)
    case .synthetic:
      #expect(try fixture.edge(kVK_ANSI_W, at: 100, down: false, source: 123) != nil)
    }
    #expect(try (fixture.edge(kVK_ANSI_W, at: 150, down: false) != nil) == (boundary == .synthetic))
    #expect(fixture.input.posted.isEmpty)
  }
}

@MainActor
private extension TypingProtectionTests.Fixture {
  func bind(_ rules: [KeyboardTriggers.Rule], run: @escaping @MainActor (String, pid_t) async -> Void) {
    keyboard.binding = .init(
      matcher: .init(rules: rules), intercepts: true, peeks: [:],
      pressPeek: { _, _ in nil }, releasePeek: { _, _ in }, run: run, runMatchedMenu: nil, runWindow: nil,
    )
  }
}
#endif
