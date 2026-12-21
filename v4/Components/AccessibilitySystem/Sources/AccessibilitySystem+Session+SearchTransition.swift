import Foundation

extension AccessibilitySystem.Session {
  struct SearchTransition: @unchecked Sendable {
    enum Command: Equatable { case openQuickly, spotlight }
    typealias Process = (pid: pid_t, launchDate: Date)
    struct Destination: Equatable {
      var request: UUID
      var command: Command
      var process: Process
      var window: AccessibilitySystem.Element
      var field: AccessibilitySystem.Element

      static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.request == rhs.request && lhs.command == rhs.command &&
          lhs.process.pid == rhs.process.pid && lhs.process.launchDate == rhs.process.launchDate &&
          lhs.window == rhs.window && lhs.field == rhs.field
      }
    }

    let id = UUID()
    let command: Command
    let process: Process
    let queue: DispatchQueue
    let application: AccessibilitySystem.Handle
    let windows: Set<AccessibilitySystem.Handle>
    let field: AccessibilitySystem.Handle?
  }
}
