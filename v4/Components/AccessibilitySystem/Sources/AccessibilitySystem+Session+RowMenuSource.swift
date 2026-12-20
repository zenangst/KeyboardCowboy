import Foundation

public extension AccessibilitySystem.Session {
  struct RowMenuSource: @unchecked Sendable {
    let focus: PointerFocus
    let row: AccessibilitySystem.Handle
    let point: CGPoint
  }
}
