import Foundation
import RuntimeEnvironment

public enum Shortcuts {
  public enum CancellationPolicy: Sendable {
    case checkBeforeLaunch
    case ignore
  }

  public enum ExecutionError: Error, Equatable {
    case executionFailed(String)
  }

  public struct Executor: Sendable {
    private let execute: @Sendable (String) async throws -> Data?

    public init() {
      self.init(environment: .production)
    }

    private init(environment: RuntimeEnvironment.Mode) {
      execute = { identifier in
        let output = try await launchShortcuts(["run", identifier], environment: environment)
        if output.status != 0 {
          throw ExecutionError.executionFailed(output.stderr.flatMap { String(data: $0, encoding: .utf8) } ?? "")
        }
        return output.stdout
      }
    }

    #if DEBUG
      init(execute: @escaping @Sendable (String) async throws -> String?) {
        self.execute = { identifier in try await execute(identifier).map { Data($0.utf8) } }
      }

      static func testing() -> Self { Self(environment: .testing) }
    #endif

    public func run(_ identifier: String, cancellation: CancellationPolicy) async throws -> String? {
      try await runOutput(identifier, cancellation: cancellation).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Preserves empty stdout as empty text; a nil result means invalid UTF-8.
    public func runCapturingStdout(_ identifier: String, cancellation: CancellationPolicy) async throws -> String? {
      let data = try await runOutput(identifier, cancellation: cancellation) ?? Data()
      return String(data: data, encoding: .utf8)
    }

    private func runOutput(_ identifier: String, cancellation: CancellationPolicy) async throws -> Data? {
      if cancellation == .checkBeforeLaunch { try Task.checkCancellation() }
      return try await execute(identifier)
    }
  }
}
