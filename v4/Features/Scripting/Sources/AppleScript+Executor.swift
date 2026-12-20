import AppleScriptRuntime
import Cocoa
import OSAKit
import RuntimeEnvironment
import System

public extension AppleScript {
  /// Uses the main thread as required by NSAppleScript and caches scripts by key only.
  /// Reusing a key reuses its compiled script even when the source or path changes.
  /// Clear the cache when the host requires recompilation. Script execution can
  /// block the main thread. Cancellation is checked before and after execution,
  /// but cannot interrupt a running script. Reentrant execution is rejected;
  /// a reentrant cache clear takes effect after execution.
  @MainActor final class Executor {
    public enum ExecutionError: Error, Equatable, Sendable {
      case reentrantExecution
    }

    private var cache: Cache
    private let env: RuntimeEnvironment.Mode
    private var isExecuting = false
    private var shouldClearCache = false

    public init(_ env: RuntimeEnvironment.Mode) {
      self.cache = Cache()
      self.env = env
    }

    /// Invalidates all compiled scripts, deferring invalidation during execution.
    public func clearCache() {
      if isExecuting {
        shouldClearCache = true
      } else {
        cache.clear()
      }
    }

    public func execute(_ filePath: FilePath, key: String) throws -> String? {
      try Task.checkCancellation()
      try beginExecution()
      defer { finishExecution() }
      if let appleScript = cache.get(for: key) {
        var errorDictionary: NSDictionary?
        return try executeCached(appleScript, error: &errorDictionary)
      }

      do {
        var errorDictionary: NSDictionary?
        let appleScript = try AppleScriptRuntime.NSAppleScript(
          env,
          contentsOf: URL(filePath: filePath.path),
          error: &errorDictionary
        )
        try Task.checkCancellation()
        try appleScript.compileAndReturnError(&errorDictionary)
        try Task.checkCancellation()
        let output = try executeCached(appleScript, error: &errorDictionary)
        cache.set(appleScript, for: key)
        return output
      } catch {
        try Task.checkCancellation()
        throw error
      }
    }

    public func execute(_ source: String, key: String) throws -> String? {
      try Task.checkCancellation()
      try beginExecution()
      defer { finishExecution() }
      if let appleScript = cache.get(for: key) {
        var errorDictionary: NSDictionary?
        return try executeCached(appleScript, error: &errorDictionary)
      }

      do {
        var errorDictionary: NSDictionary?
        let appleScript = try AppleScriptRuntime.NSAppleScript(env, source: source)
        try Task.checkCancellation()
        try appleScript.compileAndReturnError(&errorDictionary)
        try Task.checkCancellation()
        let output = try executeCached(appleScript, error: &errorDictionary)
        cache.set(appleScript, for: key)
        return output
      } catch {
        try Task.checkCancellation()
        throw error
      }
    }

    public func executeReviewed(_ snapshot: CompiledFileSnapshot) throws -> String? {
      try Task.checkCancellation()
      try beginExecution()
      defer { finishExecution() }
      let script = try snapshot.load()
      try Task.checkCancellation()
      var error: NSDictionary?
      let result = script.executeAndReturnError(&error)
      guard error == nil else { throw CocoaError(.executableLoad) }

      return result?.stringValue
    }

    private func executeCached(
      _ script: AppleScriptRuntime.NSAppleScript,
      error: AutoreleasingUnsafeMutablePointer<NSDictionary?>?
    ) throws -> String? {
      let descriptor: AppleScriptRuntime.NSAppleEventDescriptor
      do {
        descriptor = try script.executeAndReturnError(error)
      } catch {
        try Task.checkCancellation()
        throw error
      }
      try Task.checkCancellation()
      return descriptor.stringValue
    }

    private func beginExecution() throws {
      guard !isExecuting else { throw ExecutionError.reentrantExecution }

      isExecuting = true
    }

    private func finishExecution() {
      if shouldClearCache {
        cache.clear()
        shouldClearCache = false
      }
      isExecuting = false
    }
  }
}
