import Carbon
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

struct TabHoldInputTests {
  private let tab = UInt16(kVK_Tab)
  private let d = UInt16(kVK_ANSI_D)
  private let e = UInt16(kVK_ANSI_E)
  private let a = UInt16(kVK_ANSI_A)
  private let pass = TabHoldInput.Decision(forwardsInput: true)
  private let suppress = TabHoldInput.Decision(forwardsInput: false)

  @Test(arguments: [74, 75, 300])
  func `solitary tab taps once on release regardless of duration`(milliseconds: Int) {
    var input = TabHoldInput()
    #expect(input.send(tab, .down) == suppress)
    if milliseconds > 100 { #expect(input.send(tab, .repeated, at: 100) == suppress) }
    #expect(input.send(tab, .up, at: milliseconds) == .init(forwardsInput: false, effect: .tap(tab)))
    #expect(!input.awaitsSuppressedRelease)
  }

  @Test(arguments: [false, true], [false, true])
  func `chord once`(spotlight: Bool, tabUpFirst: Bool) {
    var input = TabHoldInput()
    let key = spotlight ? d : e
    let other = spotlight ? e : d
    #expect(input.send(tab, .down) == suppress)
    #expect(input.send(key, .down, at: spotlight ? 10 : 150) ==
      .init(forwardsInput: false, effect: spotlight ? .openSpotlight : .openRex))
    #expect(input.send(key, .repeated) == suppress)
    #expect(input.send(key, .down) == suppress)
    #expect(input.send(other, .down) == pass)
    #expect(input.send(other, .up) == pass)
    #expect(input.send(tabUpFirst ? tab : key, .up) == suppress)
    #expect(input.awaitsSuppressedRelease)
    #expect(input.send(tabUpFirst ? key : tab, .up) == suppress)
    #expect(!input.awaitsSuppressedRelease)
  }

  @Test(arguments: [74, 75])
  func `typing roll only taps before the hold threshold`(milliseconds: Int) {
    var input = TabHoldInput()
    #expect(input.send(tab, .down) == suppress)
    #expect(input.send(a, .down, at: milliseconds) ==
      .init(forwardsInput: true, effect: milliseconds < 75 ? .tap(tab) : nil))
    #expect(input.send(a, .up, at: 90) == pass)
    #expect(input.send(tab, .up, at: 110) == suppress)
  }

  @Test func `modified tab passes until release`() {
    var input = TabHoldInput()
    #expect(input.send(tab, .down, unmodified: false) == pass)
    #expect(input.send(tab, .down) == pass)
    #expect(input.send(d, .down) == pass)
    #expect(input.send(tab, .up) == pass)
    #expect(!input.awaitsSuppressedRelease)
  }

  @Test(arguments: [true, false])
  func `losing eligibility or adding modifier abandons chord`(eligible: Bool) {
    var input = TabHoldInput()
    #expect(input.send(tab, .down) == suppress)
    #expect(input.send(d, .down, unmodified: !eligible, eligible: eligible) == pass)
    #expect(input.send(d, .up) == pass)
    #expect(input.send(e, .down) == pass)
    #expect(input.send(tab, .up) == suppress)
    #expect(!input.awaitsSuppressedRelease)
  }

  @Test func `reconcile after gap`() {
    var input = TabHoldInput()
    #expect(input.send(tab, .down) == suppress)
    #expect(input.send(d, .down).effect == .openSpotlight)
    input.cancel()
    input.reconcile(physicallyHeldKeys: [d, e])
    #expect(input.send(d, .repeated) == suppress)
    #expect(input.send(tab, .down) == suppress)
    #expect(input.send(e, .down) == pass)
    #expect(input.send(e, .up) == pass)
    input.cancel()
    #expect(input.send(d, .up) == suppress)
    #expect(input.send(tab, .up) == suppress)
    #expect(!input.awaitsSuppressedRelease)
  }
}

private extension TabHoldInput {
  mutating func send(_ key: UInt16, _ phase: ModifierRemapping.Event.Phase, at milliseconds: Int = 0,
                     unmodified: Bool = true, eligible: Bool = true) -> Decision
  {
    receive(.init(keyCode: key, phase: phase), at: .milliseconds(milliseconds),
            isUnmodified: unmodified, isEligible: eligible)
  }
}
