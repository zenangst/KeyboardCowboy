public extension KeyboardTriggers {
  struct Binding: Codable, Equatable, Sendable {
    public struct Chord: Codable, Equatable, Sendable {
      public var key: String
      public var id: String?
      public var modifiers: [Modifier]?

      public init(key: String, id: String? = nil, modifiers: [Modifier]? = nil) {
        self.key = key
        self.id = id
        self.modifiers = modifiers
      }
    }

    public var shortcuts: [Chord]
    public var allowRepeat: Bool?
    public var keepLastPartialMatch: Bool?
    public var leaderKey: Bool?
    public var passthrough: Bool?
    public var holdDuration: Double?

    public init(
      shortcuts: [Chord],
      allowRepeat: Bool? = nil,
      keepLastPartialMatch: Bool? = nil,
      leaderKey: Bool? = nil,
      passthrough: Bool? = nil,
      holdDuration: Double? = nil,
    ) {
      self.shortcuts = shortcuts
      self.allowRepeat = allowRepeat
      self.keepLastPartialMatch = keepLastPartialMatch
      self.leaderKey = leaderKey
      self.passthrough = passthrough
      self.holdDuration = holdDuration
    }

    public var savedShortcuts: [SavedShortcut] {
      shortcuts.map { SavedShortcut(key: $0.key, modifiers: $0.modifiers ?? []) }
    }
  }
}
