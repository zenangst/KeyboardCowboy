import Foundation

public extension AccessibilitySystem.Session {
  /// Opaque across transactions. Only the originating client's serial worker can compare the handle.
  struct TextFocus: @unchecked Sendable {
    let queue: DispatchQueue
    let application: AccessibilitySystem.Handle
    let field: AccessibilitySystem.Handle
    let window: AccessibilitySystem.Handle
    var selection: String?
    var selectionRange: NSRange?
  }
}
