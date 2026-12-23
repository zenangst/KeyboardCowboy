public extension KeyboardTriggers {
  struct ClaimOptions: Sendable {
    public enum Field: String, Sendable {
      case allowRepeat, holdDuration, keepLastPartialMatch, leaderKey, passthrough, unknown
    }

    public let present: Set<Field>
    public let allowRepeat: Bool?
    public let holdDuration: Double?
    public let keepLastPartialMatch: Bool?
    public let leaderKey: Bool?
    public let passthrough: Bool?
    public let validRepeat: Bool
    public let validPartialMatch: Bool

    public init(_ binding: Binding) {
      var fields = Set<Field>()
      if binding.allowRepeat != nil { fields.insert(.allowRepeat) }
      if binding.holdDuration != nil { fields.insert(.holdDuration) }
      if binding.keepLastPartialMatch != nil { fields.insert(.keepLastPartialMatch) }
      if binding.leaderKey != nil { fields.insert(.leaderKey) }
      if binding.passthrough != nil { fields.insert(.passthrough) }
      self.init(
        present: fields, allowRepeat: binding.allowRepeat, holdDuration: binding.holdDuration,
        keepLastPartialMatch: binding.keepLastPartialMatch, leaderKey: binding.leaderKey,
        passthrough: binding.passthrough, validRepeat: true, validPartialMatch: true,
      )
    }

    public init(
      present: Set<Field>, allowRepeat: Bool?, holdDuration: Double?, keepLastPartialMatch: Bool?,
      leaderKey: Bool?, passthrough: Bool?, validRepeat: Bool, validPartialMatch: Bool,
    ) {
      self.present = present
      self.allowRepeat = allowRepeat
      self.holdDuration = holdDuration
      self.keepLastPartialMatch = keepLastPartialMatch
      self.leaderKey = leaderKey
      self.passthrough = passthrough
      self.validRepeat = validRepeat
      self.validPartialMatch = validPartialMatch
    }
  }
}
