import AccessibilitySystem
import CoreGraphics
import Foundation

public extension WindowFocus {
  enum AppCycleCommand: Sendable {
    case nextWindowInApp
    case previousWindowInApp
  }

  @MainActor
  final class AppCycleExecutor {
    private var app: (launchDate: Date, history: History)?
    private let operation: @MainActor (
      AppCycleCommand, pid_t, History?, @escaping @Sendable () -> Bool,
    ) async throws -> Bool

    public init(
      using accessibility: AccessibilitySystem.Client = .init(),
      operation: (@MainActor (
        AppCycleCommand, pid_t, History?, @escaping @Sendable () -> Bool,
      ) async throws -> Bool)? = nil,
    ) {
      self.operation = operation ?? { command, pid, history, active in
        switch command {
        case .nextWindowInApp:
          try await WindowFocus.nextWindow(in: pid, using: accessibility, isAppActive: active)
        case .previousWindowInApp:
          try await WindowFocus.previousWindow(in: pid, history: history, using: accessibility, isAppActive: active)
        }
      }
    }

    public func execute(
      _ command: AppCycleCommand,
      in processIdentifier: pid_t,
      launchDate: Date?,
      focusedWindowID: @MainActor () async throws -> CGWindowID?,
      isAppActive: @escaping @Sendable () -> Bool,
    ) async throws -> Bool {
      guard let before = try await focusedWindowID(), let launchDate else {
        app = nil
        return false
      }

      let history: History? = app.flatMap {
        guard $0.history.processIdentifier == processIdentifier, $0.launchDate == launchDate else { return nil }

        return $0.history.current == before ? $0.history : nil
      }
      let changed = try await operation(command, processIdentifier, history, isAppActive)
      if changed, let after = try await focusedWindowID(), after != before {
        app = (
          launchDate,
          .init(processIdentifier: processIdentifier, current: after, previous: before),
        )
      }

      return changed
    }
  }
}
