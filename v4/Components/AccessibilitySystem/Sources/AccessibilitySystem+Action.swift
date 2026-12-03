public extension AccessibilitySystem {
  enum Action: Sendable {
    case raise, press, pick
    /// Perform an action only if the target still advertises its exact name.
    case advertised(String)
  }
}
