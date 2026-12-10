public extension KeyboardTriggers {
  struct Decision: Equatable, Sendable {
    public enum Disposition: Equatable, Sendable {
      case passThrough
      case suppress
    }

    public let match: SequenceMatch
    public let disposition: Disposition
    /// A pending hold instead of an immediate match, in the caller's monotonic clock.
    public let holdDeadline: Duration?
    /// When the host may ask to replay an unused leader tap.
    public let leaderReplayDeadline: Duration?
    /// The single tap requested by a rapid leader. A rollover can request two taps in order.
    public var immediateReplay: Signature? { replayTaps.count == 1 ? replayTaps[0] : nil }
    public let replayTaps: [Signature]
    /// A shared consuming prefix must not be replayed as an unused leader tap.
    public let consumesPrefix: Bool

    init(
      match: SequenceMatch,
      disposition: Disposition,
      holdDeadline: Duration? = nil,
      leaderReplayDeadline: Duration? = nil,
      replayTaps: [Signature] = [],
      consumesPrefix: Bool = false,
    ) {
      self.match = match
      self.disposition = disposition
      self.holdDeadline = holdDeadline
      self.leaderReplayDeadline = leaderReplayDeadline
      self.replayTaps = replayTaps
      self.consumesPrefix = consumesPrefix
    }

    static let noMatch = Self(match: .noMatch, disposition: .passThrough)
  }
}
