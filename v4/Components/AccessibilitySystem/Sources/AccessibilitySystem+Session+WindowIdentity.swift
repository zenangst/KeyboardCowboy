import Dispatch

public extension AccessibilitySystem.Session {
  /// Only compare native handles on their originating client's worker.
  struct WindowIdentity: @unchecked Sendable {
    let queue: DispatchQueue
    let application: AccessibilitySystem.Handle
    let window: AccessibilitySystem.Handle
  }
}
