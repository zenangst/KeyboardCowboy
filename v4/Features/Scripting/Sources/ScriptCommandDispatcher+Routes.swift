import Foundation

public extension ScriptCommandDispatcher {
  /// Execution boundaries can be substituted without invoking scripts or the filesystem.
  struct Routes: Sendable {
    public var appleScriptInline: @MainActor @Sendable (String, String) async throws -> String?
    public var appleScriptFile: @Sendable (String, String) async throws -> String?
    public var reviewedAppleScriptFile: @MainActor @Sendable (AppleScript.CompiledFileSnapshot) async throws
      -> String? = { _ in
        throw CocoaError(.executableLoad)
      }

    public var jxaInline: @Sendable (String) throws -> String?
    public var shellInline: @Sendable (String) throws -> String?
    public var legacyDirectShellInline: @Sendable (String) throws -> String?
    public var shellFile: @Sendable (String) throws -> String?
    public var reviewedShellFile: @Sendable ([String]) throws -> String?
    public var contextShell: @Sendable (String, [String: String]) throws -> String? = { _, _ in
      throw CocoaError(.executableLoad)
    }

    public var clearAppleScriptCache: @Sendable () async -> Void

    public init(
      appleScriptInline: @escaping @MainActor @Sendable (String, String) async throws -> String?,
      appleScriptFile: @escaping @Sendable (String, String) async throws -> String?,
      jxaInline: @escaping @Sendable (String) throws -> String?,
      shellInline: @escaping @Sendable (String) throws -> String?,
      shellFile: @escaping @Sendable (String) throws -> String?,
      clearAppleScriptCache: @escaping @Sendable () async -> Void,
      legacyDirectShellInline: (@Sendable (String) throws -> String?)? = nil,
      reviewedShellFile: @escaping @Sendable ([String]) throws -> String? = { _ in throw CocoaError(.executableLoad) },
    ) {
      self.appleScriptInline = appleScriptInline
      self.appleScriptFile = appleScriptFile
      self.jxaInline = jxaInline
      self.shellInline = shellInline
      self.legacyDirectShellInline = legacyDirectShellInline ?? { _ in throw CocoaError(.executableLoad) }
      self.shellFile = shellFile
      self.reviewedShellFile = reviewedShellFile
      self.clearAppleScriptCache = clearAppleScriptCache
    }
  }
}
