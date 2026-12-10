import CoreGraphics
import KeyboardTriggers

extension KeyboardActivation {
  struct LeaderInput {
    private(set) var prefix: [KeyboardTriggers.Signature] = []
    private var held: Set<UInt16> = []

    var isDraining: Bool { !held.isEmpty }

    /// Completing a leader consumes its prefix. A different binding may suppress its own key
    /// without consuming that unused prefix.
    mutating func receive(
      _ signature: KeyboardTriggers.Signature, decision: KeyboardTriggers.Decision, physicalCode: UInt16? = nil, trackPair: Bool = true,
      extendsPrefix: Bool = false, completesLeader: Bool = false,
    ) -> [KeyboardTriggers.Signature] {
      if decision.disposition == .suppress, decision.match == .partial {
        let unused = extendsPrefix ? [] : takePrefix()
        prefix.append(signature)
        if trackPair { held.insert(physicalCode ?? signature.keyCode) }
        return unused
      }

      let unused = takePrefix()
      guard decision.disposition == .suppress else { return unused }

      if trackPair { held.insert(physicalCode ?? signature.keyCode) }
      return completesLeader ? [] : unused
    }

    mutating func takePrefix() -> [KeyboardTriggers.Signature] {
      defer { prefix = [] }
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
