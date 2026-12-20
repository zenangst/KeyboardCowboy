import Carbon

public extension KeyboardTriggers {
  /// Ordinary consuming v3 routes with non-repeating actions, compiled from a complete approved family.
  /// An ordinary partial survives key-up; a saved hold defers the prefix's tap until release.
  struct OriginalKeyboardSession: Sendable {
    private let matcher: Matcher
    private var prefix: [Signature] = []
    private var previousExact = false
    private var previousMiss = false
    private var lastBundle: String?
    private struct Held {
      enum Phase: Equatable {
        case waiting(Duration?), held, leafReleased, interrupted, rolledOver
      }

      let root: Signature
      let keepLastPartialMatch: Bool
      var phase: Phase

      mutating func observeEdge(at time: Duration) {
        // In v3 every incoming edge cancels the scheduled tap-to-held transition.
        if case let .waiting(deadline?) = phase { phase = time >= deadline ? .held : .waiting(nil) }
      }
    }

    private var held: Held?
    public var hasHeldPrefix: Bool { held != nil }
    public var hasPendingPrefix: Bool { !prefix.isEmpty }

    public init(rules: [Rule]) {
      matcher = Matcher(rules: rules)
    }

    public mutating func reset() {
      held = nil
      prefix.removeAll()
      keyUp()
    }

    /// Physical releases pass through. An ordinary sequence survives release of its prefix keys.
    public mutating func keyUp() {
      if held?.phase == .rolledOver { held = nil }
      previousExact = false
      previousMiss = false
    }

    public mutating func flagsChanged() {
      previousMiss = false
    }

    public mutating func flagsChanged(_ signature: Signature, at time: Duration) -> Decision {
      flagsChanged()
      held?.observeEdge(at: time)
      if let current = held, case .waiting = current.phase, signature.flags != current.root.flags {
        held?.phase = .interrupted
        return Decision(match: .noMatch, disposition: .suppress)
      }
      return .noMatch
    }

    public mutating func keyUp(_ signature: Signature, at time: Duration) -> Decision {
      keyUp()
      held?.observeEdge(at: time)
      guard let current = held, current.phase != .interrupted else { return .noMatch }
      guard signature.keyCode == current.root.keyCode else {
        if current.phase == .held, !current.keepLastPartialMatch { held?.phase = .leafReleased }
        return .noMatch
      }

      reset()
      if case .waiting = current.phase, signature.flags == current.root.flags {
        return Decision(match: .noMatch, disposition: .suppress, replayTaps: [current.root])
      }
      return .noMatch
    }

    public mutating func keyDown(
      _ signature: Signature,
      isRepeat: Bool,
      bundle: String?,
      at time: Duration? = nil,
      mayBeginHold: Bool = true
    ) -> Decision {
      if bundle != lastBundle {
        reset()
        lastBundle = bundle
      }
      var suppressEdge = false
      if let time { held?.observeEdge(at: time) }
      if let current = held {
        switch current.phase {
        case .rolledOver:
          held = nil
          // After rollover v3 still looks up the next repeat against the old partial.
          if isRepeat, case .exact = matcher.matchSequence(
            [current.root, signature],
            frontmostBundleIdentifier: bundle,
            enabledModeIDs: []
          ).decision.match {
            previousExact = true
            return Decision(match: .noMatch, disposition: .suppress)
          }
        case .interrupted: held = nil
        case _ where signature == current.root && isRepeat && !previousMiss:
          return Decision(match: .noMatch, disposition: .suppress)
        case .waiting where !isRepeat && signature != current.root:
          if signature.flags == current.root.flags {
            // The v3 tap coordinator swaps the early edge; the outer lookup re-enters
            // the root partial and emits both complete taps in typing order.
            reset()
            held = Held(root: current.root, keepLastPartialMatch: false, phase: .rolledOver)
            return Decision(match: .noMatch, disposition: .suppress, replayTaps: [current.root, signature])
          }
          held = nil
          suppressEdge = true
        default: break
        }
      }
      if !prefix.isEmpty, signature.keyCode == kVK_Escape, signature.flags == CGEventFlags.maskNonCoalesced.rawValue {
        reset()
        return Decision(match: .noMatch, disposition: .suppress)
      }
      if isRepeat, previousExact { return Decision(match: .noMatch, disposition: .suppress) }
      if isRepeat, previousMiss { return .noMatch }
      previousExact = false
      previousMiss = false
      prefix.append(signature)
      func match(_ keys: [Signature]) -> (decision: Decision, rule: Rule?) {
        let result = matcher.matchSequence(keys, frontmostBundleIdentifier: bundle, enabledModeIDs: [])
        if bundle == nil, result.rule?.disallowedBundleIdentifiers.isEmpty == false { return (.noMatch, nil) }
        return result
      }
      var result = match(prefix)
      if result.decision.match == .noMatch, prefix.count > 1 {
        // v3 retries this event once at the root, then clears the outer partial.
        result = match([signature])
        prefix.removeAll()
      }
      let decision = result.decision
      switch decision.match {
      case .partial:
        if let duration = result.rule?.holdDuration {
          guard mayBeginHold, let time, !isRepeat else { reset(); return .noMatch }

          held = Held(
            root: signature,
            keepLastPartialMatch: result.rule?.keepLastPartialMatch == true,
            phase: .waiting(time + duration)
          )
        }
      case .exact:
        if held?.phase == .held, prefix.count == 2 { prefix.removeLast() }
        else { prefix.removeAll() }
        previousExact = true
        if isRepeat { return .noMatch }
      case .noMatch, .unavailable:
        prefix.removeAll()
        previousMiss = true
      }
      return suppressEdge ? Decision(match: decision.match, disposition: .suppress) : decision
    }
  }
}
