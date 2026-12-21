import Foundation
import ProcessSystem
import RuntimeEnvironment

struct ShortcutsOutput: Sendable {
  let stdout: Data?
  let stderr: Data?
  let status: Int32
}

func launchShortcuts(
  _ arguments: [String], environment: RuntimeEnvironment.Mode,
) async throws -> ShortcutsOutput {
  let launch: @Sendable () throws -> ShortcutsOutput = {
    let process = ProcessSystem.Process(environment, launchStyle: .headless("/usr/bin/shortcuts"))
    process.executableURL = URL(filePath: "/usr/bin/shortcuts")
    process.arguments = arguments
    process.standardOutput = ProcessSystem.Pipe(environment)
    process.standardError = ProcessSystem.Pipe(environment)
    let output = try process.runAndCaptureOutputUnbounded()
    return .init(stdout: output.stdout, stderr: output.stderr, status: process.terminationStatus)
  }
  #if DEBUG
    let mock = ProcessSystem.Process.Testing.mock
    return try await Task.detached {
      try ProcessSystem.Process.Testing.$mock.withValue(mock, operation: launch)
    }
    .value
  #else
    return try await Task.detached(operation: launch).value
  #endif
}
