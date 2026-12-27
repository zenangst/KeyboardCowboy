import Commands
import FileSystem
import Foundation
import RuntimeEnvironment
import System

/// Dispatches requests without defining host cancellation or subprocess parity policies.
/// Shell and JXA calls run synchronously on this actor: a long-running command
/// delays later requests and cache invalidation. Cancellation terminates and reaps
/// the direct subprocess, but not its descendants. Output after the post-exit drain
/// deadline may be truncated.
/// Nonzero subprocess exits throw `ScriptProcessError` with status and raw output.
/// Hosts must explicitly clear the AppleScript cache when lifecycle policy requires it.
public actor ScriptCommandDispatcher {
  private let routes: Routes
  private let dependentRoutes: Routes

  public init(routes: Routes) {
    self.routes = routes
    dependentRoutes = routes
  }

  /// The same AppleScript executor is retained for all requests and cache invalidation.
  @MainActor public init(_ environment: RuntimeEnvironment.Mode, isolated: AppleScript.XPC? = nil) {
    let appleScript = AppleScript.Executor(environment)
    var configured = Self.processRoutes(environment, appleScript: appleScript, dependentOutput: false)
    isolated?.configure(&configured)
    routes = configured
    dependentRoutes = Self.processRoutes(environment, appleScript: appleScript, dependentOutput: true)
  }

  private static func processRoutes(
    _ environment: RuntimeEnvironment.Mode, appleScript: AppleScript.Executor, dependentOutput: Bool,
  ) -> Routes {
    var configured = Routes(
      appleScriptInline: { source, key in try appleScript.execute(source, key: key) },
      appleScriptFile: { path, key in
        try await appleScript.execute(FilePath(path), key: key)
      },
      jxaInline: { source in try JXA.Executor(environment, dependentOutput: dependentOutput).execute(source).0 },
      shellInline: { source in
        try ShellScript.Executor(environment, dependentOutput: dependentOutput)
          .execute(ShellScript.Builder(environment).build(source))
      },
      shellFile: { path in try ShellScript.Executor(environment).executeFile(at: path) },
      clearAppleScriptCache: { await appleScript.clearCache() },
      legacyDirectShellInline: { source in
        try ShellScript.Executor(environment, dependentOutput: dependentOutput).execute(
          ShellScript.Builder(environment).buildLegacyDirect(source), continueAfterNonzeroExit: true,
        )
      },
      reviewedShellFile: { arguments in
        try ShellScript.Executor(environment, dependentOutput: dependentOutput)
          .execute([ShellScript.Builder(environment).buildReviewedShellFile(arguments)])
      },
    )
    configured.contextShell = { source, context in
      let processes = try ShellScript.Builder(environment).build(source, contextEnvironment: context)
      return try ShellScript.Executor(environment, dependentOutput: dependentOutput).execute(processes)
    }
    configured.reviewedAppleScriptFile = { try appleScript.executeReviewed($0) }
    return configured
  }

  @MainActor public func executeReviewedAppleScriptFile(
    _ snapshot: AppleScript.CompiledFileSnapshot,
  ) async throws -> String? {
    try Task.checkCancellation()
    let output = try await routes.reviewedAppleScriptFile(snapshot)
    try Task.checkCancellation()
    return output
  }

  public func clearAppleScriptCache() async {
    await routes.clearAppleScriptCache()
  }

  /// Resolve consent on this actor immediately before dispatching the exact source.
  public func executeReviewedInlineShell(
    usesLegacyDirectShell: Bool, executableShellArguments: [String]? = nil, environment: [String: String] = [:],
    dependentOutput: Bool = false, source: @Sendable () throws -> String,
  ) throws -> String? {
    try Task.checkCancellation()
    let approvedSource = try source()
    let routes = dependentOutput ? dependentRoutes : routes
    let output: String?
    if let executableShellArguments {
      output = try routes.reviewedShellFile(executableShellArguments)
    } else if usesLegacyDirectShell {
      output = try routes.legacyDirectShellInline(approvedSource)
    } else {
      let names = Set(Command.ContextVariable.referenced(inShell: approvedSource).map(\.rawValue))
      if names.isEmpty {
        output = try routes.shellInline(approvedSource)
      } else {
        guard names == Set(environment.keys), environment.values.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) })
        else { throw CocoaError(.executableLoad) }

        output = try routes.contextShell(approvedSource, environment)
      }
    }
    try Task.checkCancellation()
    return output
  }

  public func executeReviewedInlineJXA(
    dependentOutput: Bool = false, source: @Sendable () throws -> String,
  ) throws -> String? {
    try Task.checkCancellation()
    let approvedSource = try source()
    try Task.checkCancellation()
    let output = try (dependentOutput ? dependentRoutes : routes).jxaInline(approvedSource)
    try Task.checkCancellation()
    return output
  }

  /// Resolve consent on the executor's actor, after any wait for the main thread.
  @MainActor public func executeReviewedAppleScript(id: String, source: () throws -> String) async throws -> String? {
    try Task.checkCancellation()
    let output = try await routes.appleScriptInline(source(), id)
    try Task.checkCancellation()
    return output
  }

  public func execute(_ request: ScriptRequest, interpolation: ScriptInterpolation = .init()) async throws -> String? {
    try Task.checkCancellation()
    let output: String?
    do {
      switch (request.kind, request.source) {
      case let (.appleScript, .path(path)):
        // FilePath truncates at NUL, and an empty path becomes the working directory.
        guard !path.isEmpty, !path.utf8.contains(0) else { throw CocoaError(.fileReadInvalidFileName) }

        // The legacy host routes JXA files through AppleScript too, without interpolation.
        output = try await routes.appleScriptFile((path as NSString).expandingTildeInPath, request.id)
      case let (.appleScript(.regular), .inline(source)):
        output = try await routes.appleScriptInline(interpolation.apply(to: source), request.id)
      case let (.appleScript(.jxa), .inline(source)):
        output = try routes.jxaInline(interpolation.apply(to: source))
      case let (.shellScript, .inline(source)):
        output = try routes.shellInline(interpolation.apply(to: source))
      case let (.shellScript, .path(path)):
        output = try routes.shellFile(interpolation.apply(to: path))
      }
    } catch {
      try Task.checkCancellation()
      throw error
    }
    try Task.checkCancellation()
    return output
  }
}
