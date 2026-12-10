public extension KeyboardTriggers {
  enum SequenceMatch: Equatable, Sendable {
    case noMatch
    case partial
    case unavailable
    case exact(String)
  }
}
