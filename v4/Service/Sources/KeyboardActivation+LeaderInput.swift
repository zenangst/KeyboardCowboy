import CoreGraphics
import KeyboardTriggers

extension KeyboardActivation {
  struct LeaderInput {
    private(set) var prefix: KeyboardTriggers.Signature?
    private var held: Set<UInt16> = []

    var isDraining: Bool { !held.isEmpty }

    /// Only two-chord leader rules can return a suppressing decision.
    /// An exact suppressing match consumes the prefix; any other decision leaves it unused.
    mutating func receive(
      _ signature: KeyboardTriggers.Signature, decision: KeyboardTriggers.Decision,
    ) -> KeyboardTriggers.Signature? {
      let unused = takePrefix()
      guard decision.disposition == .suppress else { return unused }

      held.insert(signature.keyCode)
      if decision.match == .partial {
        prefix = signature
        return unused
      }
      return nil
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
