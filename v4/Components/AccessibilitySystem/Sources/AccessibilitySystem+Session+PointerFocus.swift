import Foundation

public extension AccessibilitySystem.Session {
  struct PointerFocus: @unchecked Sendable {
    let window: WindowIdentity
    let element: AccessibilitySystem.Handle
    let range: NSRange?
    let bounds: CGRect?
    let editorFrame: CGRect?

    func matches(_ root: AccessibilitySystem.Handle, on worker: DispatchQueue) -> Bool {
      window.queue === worker && element == root
    }
  }
}
