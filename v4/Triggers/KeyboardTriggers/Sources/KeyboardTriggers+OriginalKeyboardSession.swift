import Carbon

public extension KeyboardTriggers {
  /// Ordinary consuming v3 routes with non-repeating actions, compiled from a complete approved family.
  /// Unlike an explicit v4 leader, a partial has no timer and its consumed down is never replayed.
  struct OriginalKeyboardSession: Sendable {
    private let matcher: Matcher
    private var prefix: [Signature] = []
    private var previousExact = false
    private var previousMiss = false
    private var lastBundle: String?

    public init(rules: [Rule]) {
      matcher = Matcher(rules: rules)
    }

    public mutating func reset() {
      prefix.removeAll()
      keyUp()
    }

    /// Physical releases pass through. An ordinary sequence survives release of its prefix keys.
    public mutating func keyUp() {
      previousExact = false
      previousMiss = false
    }

    public mutating func flagsChanged() {
      previousMiss = false
    }

    public mutating func keyDown(_ signature: Signature, isRepeat: Bool, bundle: String?) -> Decision {
      if bundle != lastBundle {
        reset()
        lastBundle = bundle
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
      var decision = matcher.matchSequence(prefix, frontmostBundleIdentifier: bundle, enabledModeIDs: []).decision
      if decision.match == .noMatch, prefix.count > 1 {
        // v3 retries this event once at the root, then clears the outer partial.
        decision = matcher.matchSequence([signature], frontmostBundleIdentifier: bundle, enabledModeIDs: []).decision
        prefix.removeAll()
      }
      switch decision.match {
      case .partial: break
      case .exact:
        prefix.removeAll()
        previousExact = true
        if isRepeat { return .noMatch }
      case .noMatch:
        prefix.removeAll()
        previousMiss = true
      }
      return decision
    }
  }
}
