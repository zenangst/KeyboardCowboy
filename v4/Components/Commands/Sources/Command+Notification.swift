public extension Command {
  /// Preserve saved values for round trips and approval fingerprints, not as presentation choices.
  enum Notification: String, Codable, CaseIterable, Sendable {
    case bezel, commandPanel, capsule

    public var displayValue: String { "Notification" }
  }
}
