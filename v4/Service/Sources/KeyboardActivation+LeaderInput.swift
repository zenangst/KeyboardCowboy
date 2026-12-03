import CoreGraphics
import KeyboardTriggers

extension KeyboardActivation {
  struct LeaderInput {
    private(set) var prefix: KeyboardTriggers.Signature?
    private var held: Set<UInt16> = []

    var isDraining: Bool { !held.isEmpty }

    /// Completing a leader consumes its prefix. A different binding may suppress its own key
    /// without consuming that unused prefix.
    mutating func receive(
      _ signature: KeyboardTriggers.Signature, decision: KeyboardTriggers.Decision, completesLeader: Bool = false,
    ) -> KeyboardTriggers.Signature? {
      let unused = takePrefix()
      guard decision.disposition == .suppress else { return unused }

      held.insert(signature.keyCode)
      if decision.match == .partial {
        prefix = signature
        return unused
      }
      return completesLeader ? nil : unused
    }

    mutating func takePrefix() -> KeyboardTriggers.Signature? {
      defer { prefix = nil }
      return prefix
    }

    mutating func suppressPairEvent(_ type: CGEventType, keyCode: UInt16, isRepeat: Bool) -> Bool {
      switch type {
      case .keyUp: held.remove(keyCode) != nil
      case .keyDown where isRepeat: held.contains(keyCode)
      default: false
      }
    }
  }
}
