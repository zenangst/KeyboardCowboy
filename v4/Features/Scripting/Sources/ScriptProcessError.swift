import Foundation

/// A script subprocess that exited unsuccessfully. Output is captured as raw
/// bytes so diagnostics are preserved even when they are not UTF-8.
public struct ScriptProcessError: Swift.Error, Sendable, LocalizedError {
  public enum Reason: Sendable {
    case exit
    case signal
  }

  public let status: Int32
  public let reason: Reason
  public let stdout: Data
  public let stderr: Data

  public var errorDescription: String? {
    let termination = reason == .signal ? "terminated by signal \(status)" : "exited with status \(status)"
    let output = diagnostic(stdout)
    let error = diagnostic(stderr)
    return "Script process \(termination)." + (output.isEmpty ? "" : "\nstdout: \(output)")
      + (error.isEmpty ? "" : "\nstderr: \(error)")
  }

  /// Preserve the readable parts of non-UTF-8 output and repair only malformed sequences.
  private func diagnostic(_ bytes: Data) -> String {
    String(unsafeUninitializedCapacity: bytes.count) { bytes.copyBytes(to: $0) }
  }
}
