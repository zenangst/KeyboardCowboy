import Foundation

public extension AccessibilitySystem.Session {
  struct AddressTransition: @unchecked Sendable {
    public let id = UUID()
    let profile: UUID
    let source: WindowIdentity
    let field: AccessibilitySystem.Handle
    let windows: Set<AccessibilitySystem.Handle>
  }
}
