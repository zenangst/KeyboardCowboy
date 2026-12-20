import Foundation

extension AccessibilitySystem.Session {
  struct SearchTransition: @unchecked Sendable {
    enum Command { case openQuickly, spotlight }
    typealias Process = (pid: pid_t, launchDate: Date)
    typealias Destination = (
      request: UUID,
      command: Command,
      process: Process,
      window: AccessibilitySystem.Element,
      field: AccessibilitySystem.Element
    )

    let id = UUID()
    let command: Command
    let process: Process
    let queue: DispatchQueue
    let application: AccessibilitySystem.Handle
    let windows: Set<AccessibilitySystem.Handle>
    let field: AccessibilitySystem.Handle?
  }
}
