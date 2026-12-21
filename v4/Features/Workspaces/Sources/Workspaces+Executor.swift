public extension Workspaces {
  /// Keeps activation intent across executors that supply per-run callbacks.
  @MainActor
  final class ActivationHistory {
    public fileprivate(set) var current: SavedWorkspace?
    public fileprivate(set) var previous: SavedWorkspace?
    fileprivate var activating = false

    public init() {}

    /// A default can establish the active Workspace without dispatching any effects.
    public func seedCurrent(_ workspace: SavedWorkspace) {
      guard !activating, current == nil else { return }

      current = workspace
    }
  }

  @MainActor
  final class Executor<Snapshot: Sendable> {
    public enum Outcome: Equatable, Sendable {
      case completed
      case noPreviousWorkspace
      case emptyStage
      case alreadyActivating
    }

    public var current: SavedWorkspace? { history.current }
    public var previous: SavedWorkspace? { history.previous }

    private let history: ActivationHistory
    private(set) var pendingIndex: Task<Void, Never>?
    private let captureSnapshot: @MainActor () async throws -> Snapshot
    private let runChild: @MainActor (Step, Snapshot) async throws -> Void
    private let runTiling: @MainActor (Tiling, Snapshot) async throws -> Void
    private let resetFocus: @MainActor () async -> Void
    private let sleep: @MainActor (Duration) async throws -> Void
    private let readFocusState: (@MainActor () -> FocusState)?
    private let indexTiling: (@MainActor () -> Void)?

    /// `runChild` must start with empty runtime variables and discard child
    /// state. `runTiling` is direct: do not toggle Fill or dispatch it as a child.
    public init(
      history: ActivationHistory = .init(),
      captureSnapshot: @escaping @MainActor () async throws -> Snapshot,
      runChild: @escaping @MainActor (Step, Snapshot) async throws -> Void,
      runTiling: @escaping @MainActor (Tiling, Snapshot) async throws -> Void,
      resetFocus: @escaping @MainActor () async -> Void = {},
      sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
      readFocusState: (@MainActor () -> FocusState)? = nil,
      indexTiling: (@MainActor () -> Void)? = nil,
    ) {
      self.history = history
      self.captureSnapshot = captureSnapshot
      self.runChild = runChild
      self.runTiling = runTiling
      self.resetFocus = resetFocus
      self.sleep = sleep
      self.readFocusState = readFocusState
      self.indexTiling = indexTiling
    }

    deinit { pendingIndex?.cancel() }

    /// Cancel deferred indexing when the owner is torn down or its context changes.
    public func cancelPendingIndex() {
      pendingIndex?.cancel()
      pendingIndex = nil
    }

    public func activate(
      _ workspace: SavedWorkspace, input: ActivationInput, parentSnapshot: Snapshot,
    ) async throws -> Outcome {
      try await activate(workspace, input: input, parentSnapshot: parentSnapshot, returning: false)
    }

    public func activatePrevious(input: ActivationInput, parentSnapshot: Snapshot) async throws -> Outcome {
      try Task.checkCancellation()
      guard !history.activating else { return .alreadyActivating }
      guard let previous else { return .noPreviousWorkspace }

      return try await activate(previous, input: input, parentSnapshot: parentSnapshot, returning: true)
    }

    private func activate(
      _ workspace: SavedWorkspace, input: ActivationInput, parentSnapshot: Snapshot, returning: Bool,
    ) async throws -> Outcome {
      try Task.checkCancellation()
      guard !history.activating else { return .alreadyActivating }

      history.activating = true
      defer { history.activating = false }
      cancelPendingIndex()

      // Commit intent before effects, as v3 does. Failed effects do not roll back history.
      if current?.id != workspace.id { history.previous = current }
      history.current = workspace
      let steps = workspace.workspace.expand(
        catalog: input.catalog, runningApplications: input.runningApplications, windows: input.windows,
        frontmostBundleIdentifier: input.frontmostBundleIdentifier,
        dynamicBundleIdentifiers: input.membership.bundleIdentifiers(for: workspace.id),
        stageManagerEnabled: input.stageManagerEnabled, onlyUnhide: returning ? true : nil,
      )
      if steps.isEmpty, input.stageManagerEnabled { return .emptyStage }

      do {
        try await runSteps(
          steps, workspace: workspace, input: input, parentSnapshot: parentSnapshot, returning: returning,
        )
        try Task.checkCancellation()
      } catch {
        if error is CancellationError || Task.isCancelled {
          await resetFocus()
          throw CancellationError()
        }
        throw error
      }
      await resetFocus()
      try Task.checkCancellation()
      if let indexTiling {
        pendingIndex = Task { [sleep] in
          do {
            try await sleep(.milliseconds(375))
            try Task.checkCancellation()
            indexTiling()
          } catch {
            // A superseded or interrupted delay must not index stale state.
          }
        }
      }
      return .completed
    }

    private func runSteps(
      _ steps: [Step], workspace: SavedWorkspace, input: ActivationInput, parentSnapshot: Snapshot, returning: Bool,
    ) async throws {
      var awaitedApplications = Set<String>()
      for (index, step) in steps.enumerated() {
        try Task.checkCancellation()
        if case let .tiling(tiling) = step {
          if !returning { try await runTiling(tiling, parentSnapshot) }
          continue
        }
        let snapshot = try await captureSnapshot()
        try Task.checkCancellation()
        try await runChild(step, snapshot)
        try Task.checkCancellation()
        recordAwaitedApplication(step, into: &awaitedApplications)
        if index == steps.count - 1 {
          try await runFocusFallback(workspace, input: input, awaitedApplications: awaitedApplications)
        }
        if case let .hideAllApps(_, delay?) = step, delay > 0 {
          try await sleep(.milliseconds(delay))
        }
      }
    }

    private func recordAwaitedApplication(_ step: Step, into applications: inout Set<String>) {
      guard case let .application(application) = step,
            application.modifiers.contains(.waitForAppToLaunch) else { return }

      applications.insert(application.application.bundleIdentifier)
    }

    private func runFocusFallback(
      _ workspace: SavedWorkspace, input: ActivationInput, awaitedApplications: Set<String>,
    ) async throws {
      guard let readFocusState else { return }

      try await sleep(.milliseconds(50))
      try Task.checkCancellation()
      guard let fallback = workspace.focusFallback(
        catalog: input.catalog, state: readFocusState(), awaitedApplications: awaitedApplications,
      ) else { return }

      let snapshot = try await captureSnapshot()
      try Task.checkCancellation()
      try await runChild(fallback, snapshot)
      try Task.checkCancellation()
    }
  }
}
