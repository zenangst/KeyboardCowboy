public extension ModifierRemapping {
  /// Opt-in value state for one dual-role key. A host supplies monotonic time
  /// and applies the logical transitions; this session never posts events.
  struct Session: Sendable {
    public private(set) var rule: Rule?
    private var state: State = .idle
    private var discardedReleases: Set<UInt16> = []
    private var physicalKeys: [UInt16: Bool] = [:]
    private var hasPhysicalBaseline = true

    private enum State: Sendable {
      case idle
      case pending(since: Duration)
      case holding(ownsOutput: Bool)
    }

    /// Starts at a known all-keys-up boundary.
    public init(rule: Rule? = nil) {
      self.rule = rule
    }

    public var holdDeadline: Duration? {
      guard let rule, case let .pending(start) = state else { return nil }

      return start + rule.holdDuration
    }

    /// Keep intercepting after disable only long enough to consume an up
    /// whose down was suppressed.
    public var awaitsSuppressedRelease: Bool { !discardedReleases.isEmpty }

    /// Commits a pending hold at the deadline even if no further key arrives.
    public mutating func advance(to time: Duration) -> [Event] {
      guard let deadline = holdDeadline, time >= deadline else { return [] }

      return beginHold()
    }

    public mutating func receive(_ event: Event, at time: Duration) -> Decision {
      switch event.phase {
      case .down, .repeated: physicalKeys[event.keyCode] = true
      case .up: physicalKeys[event.keyCode] = hasPhysicalBaseline ? nil : false
      }
      // A delayed v3 hold timer can lose to an in-window release. Once a
      // logical hold has actually been delivered its release must not also tap.
      let canStillTap = if let rule, let window = rule.tapDuration, case let .pending(start) = state {
        event.keyCode == rule.source.keyCode && event.phase == .up && time <= start + window
      } else { false }
      let due = canStillTap ? [] : advance(to: time)
      if discardedReleases.contains(event.keyCode) {
        if event.phase != .repeated { discardedReleases.remove(event.keyCode) }
        // A fresh down can follow a release lost during a stream disruption.
        if event.phase != .down { return .init(output: due, forwardsInput: false) }
      }
      guard let rule else { return .init(output: due, forwardsInput: true) }

      let source = rule.source.keyCode
      guard event.keyCode == source else {
        let chord = event.phase == .down ? beginHold() : []
        return .init(output: due + chord, forwardsInput: true)
      }

      return receiveSource(event, at: time, rule: rule, due: due)
    }

    private mutating func receiveSource(_ event: Event, at time: Duration, rule: Rule, due: [Event]) -> Decision {
      switch (state, event.phase) {
      case (.idle, .down):
        state = .pending(since: time)
      case (.idle, .up), (.idle, .repeated):
        return .init(output: due, forwardsInput: true)
      case let (.pending(start), .up):
        state = .idle
        guard time >= start, physicalKeys[rule.tapKeyCode].map({ !$0 }) ?? hasPhysicalBaseline else {
          return .init(output: due, forwardsInput: false)
        }

        return .init(output: [.init(keyCode: rule.tapKeyCode, phase: .down),
                              .init(keyCode: rule.tapKeyCode, phase: .up)], forwardsInput: false)
      case let (.holding(ownsOutput), .up):
        state = .idle
        let release: [Event] = ownsOutput ? [.init(keyCode: rule.holdModifier.keyCode, phase: .up)] : []
        return .init(output: due + release, forwardsInput: false)
      default:
        break
      }
      return .init(output: due, forwardsInput: false)
    }

    /// Discard pending taps when the stream is disrupted. Without a fresh
    /// physical snapshot, only observed releases make a tap target eligible.
    /// Return cleanup for a logical hold and suppress its stale physical up.
    /// If output failed, use `OutputDelivery.recover` instead of sending this
    /// returned cleanup: it only releases presses accepted by the sink.
    public mutating func reset(physicallyHeldKeys: Set<UInt16>? = nil) -> [Event] {
      hasPhysicalBaseline = physicallyHeldKeys != nil
      physicalKeys = Dictionary(uniqueKeysWithValues: (physicallyHeldKeys ?? []).map { ($0, true) })
      return cancelPress()
    }

    /// Reset the old rule before changing it. The caller must apply any cleanup.
    public mutating func updateRule(_ rule: Rule?) -> [Event] {
      guard self.rule != rule else { return [] }

      let cleanup = cancelPress()
      self.rule = rule
      return cleanup
    }

    private mutating func cancelPress() -> [Event] {
      guard let rule else { return [] }

      defer { state = .idle }
      switch state {
      case .idle: return []
      case .pending:
        discardedReleases.insert(rule.source.keyCode)
        return []
      case let .holding(ownsOutput):
        discardedReleases.insert(rule.source.keyCode)
        return ownsOutput ? [.init(keyCode: rule.holdModifier.keyCode, phase: .up)] : []
      }
    }

    private mutating func beginHold() -> [Event] {
      guard let rule, case .pending = state else { return [] }

      let output = rule.holdModifier.keyCode
      // Never claim or release a distinct modifier already held physically.
      let ownsOutput = output == rule.source.keyCode || (physicalKeys[output].map { !$0 } ?? hasPhysicalBaseline)
      state = .holding(ownsOutput: ownsOutput)
      return ownsOutput ? [.init(keyCode: output, phase: .down)] : []
    }
  }
}
