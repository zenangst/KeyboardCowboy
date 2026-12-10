import Carbon
import ModifierRemappingFeature

struct TabHoldInput {
  enum Effect: Equatable { case tap(UInt16), openSpotlight, openRex }

  struct Decision: Equatable {
    let forwardsInput: Bool
    let effect: Effect?

    init(forwardsInput: Bool, effect: Effect? = nil) {
      self.forwardsInput = forwardsInput
      self.effect = effect
    }
  }

  private static let tab = UInt16(kVK_Tab)
  private static let actions: [UInt16: Effect] = [
    UInt16(kVK_ANSI_D): .openSpotlight, UInt16(kVK_ANSI_E): .openRex,
  ]

  private var held: Set<UInt16> = []
  private var swallowed: Set<UInt16> = []
  private var tapDeadline: Duration?
  private var solitaryTab = false

  var awaitsSuppressedRelease: Bool { !swallowed.isEmpty }
  var pendingTab: Bool { tapDeadline != nil }

  mutating func cancel() {
    tapDeadline = nil
  }

  mutating func reconcile(physicallyHeldKeys: Set<UInt16>) {
    held = physicallyHeldKeys
    swallowed.formIntersection(held)
  }

  mutating func receive(_ event: ModifierRemapping.Event, at time: Duration,
                        isUnmodified: Bool, isEligible: Bool) -> Decision
  {
    let key = event.keyCode
    if key != Self.tab { solitaryTab = false }
    if !isEligible || !isUnmodified { cancel() }

    switch event.phase {
    case .up:
      held.remove(key)
      let owned = swallowed.remove(key) != nil
      if key == Self.tab, let deadline = tapDeadline {
        cancel()
        return .init(forwardsInput: false, effect: solitaryTab || time < deadline ? .tap(Self.tab) : nil)
      }
      return .init(forwardsInput: !owned)
    case .repeated:
      held.insert(key)
      return .init(forwardsInput: !swallowed.contains(key))
    case .down:
      guard held.insert(key).inserted else { return .init(forwardsInput: !swallowed.contains(key)) }
      guard isEligible, isUnmodified else { return .init(forwardsInput: true) }

      if key == Self.tab {
        swallowed.insert(key)
        solitaryTab = held.count == 1
        tapDeadline = time + .milliseconds(75)
        return .init(forwardsInput: false)
      }
      if let deadline = tapDeadline {
        if let action = Self.actions[key] {
          cancel()
          swallowed.insert(key)
          return .init(forwardsInput: false, effect: action)
        }
        if time < deadline {
          cancel()
          return .init(forwardsInput: true, effect: .tap(Self.tab))
        }
      }
      return .init(forwardsInput: true)
    }
  }
}
