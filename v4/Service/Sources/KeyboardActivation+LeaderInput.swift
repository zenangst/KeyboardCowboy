import CoreGraphics
import KeyboardTriggers

extension KeyboardActivation {
  struct LeaderInput {
    private(set) var prefix: [KeyboardTriggers.Signature] = []
    private struct PhysicalKey: Hashable {
      let code: UInt16
      let keyboardType: Int64
      let sourcePID: Int64
    }

    private var held: Set<PhysicalKey> = []

    var isDraining: Bool { !held.isEmpty }

    mutating func own(keyCode: UInt16, keyboardType: Int64, sourcePID: Int64) {
      held.insert(.init(code: keyCode, keyboardType: keyboardType, sourcePID: sourcePID))
    }

    /// Completing a leader consumes its prefix. A different binding may suppress its own key
    /// without consuming that unused prefix.
    mutating func receive(
      _ signature: KeyboardTriggers.Signature, decision: KeyboardTriggers.Decision, physicalCode: UInt16? = nil,
      trackPair: Bool = true,
      extendsPrefix: Bool = false, completesLeader: Bool = false, keyboardType: Int64 = 0, sourcePID: Int64 = 0,
    ) -> [KeyboardTriggers.Signature] {
      if decision.disposition == .suppress, decision.match == .partial {
        let unused = extendsPrefix ? [] : takePrefix()
        if !decision.consumesPrefix { prefix.append(signature) }
        if trackPair { held.insert(.init(
          code: physicalCode ?? signature.keyCode,
          keyboardType: keyboardType,
          sourcePID: sourcePID,
        )) }
        return unused
      }

      let unused = takePrefix()
      guard decision.disposition == .suppress else { return unused }

      if trackPair { held.insert(.init(
        code: physicalCode ?? signature.keyCode,
        keyboardType: keyboardType,
        sourcePID: sourcePID,
      )) }
      return completesLeader || decision.match == .unavailable ? [] : unused
    }

    mutating func takePrefix() -> [KeyboardTriggers.Signature] {
      defer { prefix = [] }
      return prefix
    }

    mutating func suppressPairEvent(
      _ type: CGEventType,
      keyCode: UInt16,
      isRepeat _: Bool,
      keyboardType: Int64 = 0,
      sourcePID: Int64 = 0,
    ) -> Bool {
      let key = PhysicalKey(code: keyCode, keyboardType: keyboardType, sourcePID: sourcePID)
      return switch type {
      case .keyUp: held.remove(key) != nil
      case .keyDown: held.contains(key)
      default: false
      }
    }
  }
}
