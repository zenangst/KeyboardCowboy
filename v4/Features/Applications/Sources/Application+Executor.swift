import ApplicationSystem
import Commands
import CoreGraphics
import RuntimeEnvironment
import UserSpace

public extension Application {
  final class Executor: Sendable {
    struct Operations: Sendable {
      let activate: Operation.Activate
      let bringToFront: Operation.BringToFront
      let close: Operation.Close
      let hide: Operation.Hide
      let launch: Operation.Launch
      let unhide: Operation.Unhide
      let wait: Operation.Wait
    }

    private let env: RuntimeEnvironment.Mode
    private let operation: Operations
    private let workspace: Application.Workspace
    private let windowOwnerNames: (@Sendable () async -> [String])?
    private let willExecute: (@Sendable (Command.Application) async -> Void)?
    private let selfApplication: SelfApplicationHandler?
    private let peekRelease: (@Sendable (Command.Application) async -> PeekReleaseAction)?

    /// The host supplies eligible release events, cached window owners and optional adapters.
    /// Supply `windowOwnerNames` for ordinary-open parity. If omitted, a successful
    /// frontmost activation skips reopening/Bring All to Front, and a non-frontmost
    /// launch skips window-dependent post-launch activation. An empty array instead
    /// enables the no-tracked-windows paths. Background/Electron opens bypass it.
    public convenience init(
      _ env: RuntimeEnvironment.Mode,
      windowOwnerNames: (@Sendable () async -> [String])? = nil,
      willExecute: (@Sendable (Command.Application) async -> Void)? = nil,
      selfApplication: SelfApplicationHandler? = nil,
      peekRelease: (@Sendable (Command.Application) async -> PeekReleaseAction)? = nil,
      sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    ) {
      self.init(env, wait: Operation.Wait(env, sleep: sleep), windowOwnerNames: windowOwnerNames,
                willExecute: willExecute, selfApplication: selfApplication, peekRelease: peekRelease)
    }

    init(
      _ env: RuntimeEnvironment.Mode,
      wait: Operation.Wait,
      windowOwnerNames: (@Sendable () async -> [String])? = nil,
      willExecute: (@Sendable (Command.Application) async -> Void)? = nil,
      selfApplication: SelfApplicationHandler? = nil,
      peekRelease: (@Sendable (Command.Application) async -> PeekReleaseAction)? = nil,
    ) {
      self.env = env
      operation = Operations(
        activate: Operation.Activate(env),
        bringToFront: Operation.BringToFront(env),
        close: Operation.Close(env),
        hide: Operation.Hide(env),
        launch: Operation.Launch(env),
        unhide: Operation.Unhide(env),
        wait: wait,
      )
      workspace = Application.Workspace(env)
      self.windowOwnerNames = windowOwnerNames
      self.willExecute = willExecute
      self.selfApplication = selfApplication
      self.peekRelease = peekRelease
    }

    /// Execution cooperatively respects task cancellation; callers control task ownership.
    /// The only-if-not-running guard is evaluated on every call, including peek
    /// releases, matching the legacy runner. Hosts must serialize a peek release
    /// after its press execution to prevent a late launch overriding the release.
    @discardableResult
    public func execute(
      _ command: Command.Application,
      cgEventType: CGEventType?,
      snapshot: UserSpace.Snapshot,
    ) async throws -> UserSpace.Snapshot {
      try Task.checkCancellation()
      await willExecute?(command)
      try Task.checkCancellation()
      let shouldSkip = shouldSkipBecauseApplicationIsRunning(for: command)
      try Task.checkCancellation()
      guard !shouldSkip else {
        return snapshot
      }

      let bundleIdentifier = ApplicationSystem.BundleIdentifier(command.application.bundleIdentifier)
      if let selfApplication, selfApplication.bundleIdentifier == bundleIdentifier {
        await selfApplication.open()
        try Task.checkCancellation()
        return snapshot
      }

      switch command.action {
      case .open:
        try await open(command)
        try Task.checkCancellation()
        return await snapshot.refreshing(frontmost: workspace.frontmostApplication)
      case .close:
        try await operation.close(bundleIdentifier)
        try Task.checkCancellation()
        return await snapshot.refreshing(frontmost: workspace.frontmostApplication)
      case .hide:
        await operation.hide(bundleIdentifier, snapshot: snapshot)
      case .unhide:
        await operation.unhide(bundleIdentifier, snapshot: snapshot)
      case .peek:
        guard let cgEventType else { return snapshot }

        try await executePeek(command, bundleIdentifier: bundleIdentifier, snapshot: snapshot, cgEventType: cgEventType)
      }
      try Task.checkCancellation()
      return snapshot
    }

    // MARK: Private methods

    private func executePeek(
      _ command: Command.Application,
      bundleIdentifier: ApplicationSystem.BundleIdentifier,
      snapshot: UserSpace.Snapshot,
      cgEventType: CGEventType,
    ) async throws {
      switch cgEventType {
      case .keyUp:
        let releaseAction = await peekRelease?(command) ?? .hide
        try Task.checkCancellation()
        switch releaseAction {
        case .hide: await operation.hide(bundleIdentifier, snapshot: snapshot)
        case let .open(previous): try await open(previous)
        case .none: break
        }
      case .keyDown: try await open(command)
      default: break
      }
    }

    private func open(_ command: Command.Application) async throws {
      if command.requiresLaunchAndWait {
        try await operation.launch(at: command.application.path, with: command.modifiers)
        try Task.checkCancellation()
        try await operation.wait(for: ApplicationSystem.BundleIdentifier(command.application.bundleIdentifier))
        return
      }

      let bundleIdentifier = ApplicationSystem.BundleIdentifier(command.application.bundleIdentifier)
      let owners = await windowOwnerNames?()
      try Task.checkCancellation()
      let isFrontMostApplication = bundleIdentifier == workspace.frontmostApplication?.bundleIdentifier

      if isFrontMostApplication {
        try await openFrontmost(command, bundleIdentifier: bundleIdentifier, owners: owners)
      } else {
        try await operation.launch(at: command.application.path, with: command.modifiers)
        try Task.checkCancellation()
        if let owners {
          if owners.contains(command.application.bundleName) {
            // Legacy treats post-launch activation as best effort.
            operation.activate(bundleIdentifier)
          } else {
            guard let target = ApplicationSystem.RunningApplication.application(with: bundleIdentifier, env: env) else {
              return
            }

            try Task.checkCancellation()
            if let frontmost = workspace.frontmostApplication {
              target.activate(from: frontmost, options: .activateAllWindows)
            } else {
              target.activate(options: .activateAllWindows)
            }
          }
        }
      }

      try Task.checkCancellation()
      guard command.modifiers.contains(.waitForAppToLaunch),
            ApplicationSystem.RunningApplication.application(with: bundleIdentifier, env: env)?
              .isFinishedLaunching != true
      else { return }

      // Match legacy behavior: a timeout does not fail the command.
      try await operation.wait(for: bundleIdentifier)
    }

    private func openFrontmost(
      _ command: Command.Application,
      bundleIdentifier: ApplicationSystem.BundleIdentifier,
      owners: [String]?,
    ) async throws {
      let result = operation.activate(bundleIdentifier)
      try Task.checkCancellation()
      switch result {
      case .activated:
        guard let owners else { return }

        if owners.contains(command.application.bundleName) {
          do {
            try await operation.launch(at: command.application.path, with: command.modifiers)
          } catch is CancellationError {
            throw CancellationError()
          } catch {
            try Task.checkCancellation()
            try operation.bringToFront()
          }
        } else {
          // Keep fallback work owned by this task rather than detaching it.
          try operation.bringToFront()
        }
      case .cancelled: throw CancellationError()
      case .missingFrontmost, .missingTarget, .rejected: try operation.bringToFront()
      }
    }

    private func shouldSkipBecauseApplicationIsRunning(for command: Command.Application) -> Bool {
      guard command.modifiers.contains(.onlyIfNotRunning) else { return false }

      return ApplicationSystem.RunningApplication.application(
        with: ApplicationSystem.BundleIdentifier(command.application.bundleIdentifier), env: env,
      ) != nil
    }
  }
}

private extension Command.Application {
  var requiresLaunchAndWait: Bool {
    modifiers.contains(.background) || application.metadata.isElectron
  }
}
