public extension AccessibilitySystem.Session {
  struct TabTransition: @unchecked Sendable {
    let window: WindowIdentity
    let group: AccessibilitySystem.Handle
    let tab: AccessibilitySystem.Handle
    let previousPane: AccessibilitySystem.Handle
    let title: String
  }
}
