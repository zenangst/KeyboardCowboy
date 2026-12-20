import Foundation

public extension AccessibilitySystem.Session {
  /// Session-local AX observations, not evidence of click causality or permission to act.
  struct PlayerEvidence: Equatable {
    let window, player, parent: AccessibilitySystem.Element
    let pid: pid_t
    let document: Data
    let description: String
    let role: AccessibilitySystem.Role
    public let frame: CGRect
    var menu: AccessibilitySystem.Element?
  }
}
