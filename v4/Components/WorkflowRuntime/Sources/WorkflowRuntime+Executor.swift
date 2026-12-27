public extension WorkflowRuntime {
  @MainActor
  struct Executor<Payload: Sendable, Snapshot: Sendable> {
    public typealias Dispatch = @MainActor (
      Step<Payload>,
      Request<Payload>,
      Context<Snapshot>,
    ) async throws -> CommandResult<Snapshot>

    public typealias NestedDispatch = @MainActor (
      Step<Payload>,
      Request<Payload>,
      Context<Snapshot>,
      RunChild,
    ) async throws -> CommandResult<Snapshot>

    /// Classifies ordinary failures in the run's lane, including inline children.
    /// Cancellation does not reach this policy.
    public typealias FailurePolicy = @MainActor (Step<Payload>, any Error, Lane) -> FailureDecision

    private let dispatch: NestedDispatch
    private let failurePolicy: FailurePolicy
    private let sleep: @MainActor (Duration) async throws -> Void

    public init(
      failurePolicy: @escaping FailurePolicy = { _, _, _ in .proceed },
      sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
      dispatch: @escaping Dispatch,
    ) {
      self.init(failurePolicy: failurePolicy, sleep: sleep, dispatchingNested: { step, request, context, _ in
        try await dispatch(step, request, context)
      })
    }

    public init(
      failurePolicy: @escaping FailurePolicy = { _, _, _ in .proceed },
      sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
      dispatchingNested: @escaping NestedDispatch,
    ) {
      dispatch = dispatchingNested
      self.failurePolicy = failurePolicy
      self.sleep = sleep
    }

    /// Runs one ordered list; the caller owns its task. The lane only controls delays
    /// here; use `Scheduler` for replacement. Ordinary failures continue by default.
    /// Cancellation always throws and does not roll back dispatched effects.
    public func run(
      _ request: Request<Payload>,
      from initialContext: Context<Snapshot>,
      lane: Lane = .serial,
    ) async throws -> Result<Snapshot> {
      try await run(request, from: initialContext, lane: lane, policy: .laneDefault, ancestors: [])
    }

    func run(
      _ request: Request<Payload>,
      from initialContext: Context<Snapshot>,
      lane: Lane,
      policy: ChildPolicy,
      ancestors: Set<String>,
      forwardsPartialContext: Bool = false,
    ) async throws -> Result<Snapshot> {
      try Task.checkCancellation()
      guard !ancestors.contains(request.workflowID) else {
        throw ReentryError(workflowID: request.workflowID)
      }

      let path = ancestors.union([request.workflowID])
      let enabled = Request(workflowID: request.workflowID, origin: request.origin,
                            steps: request.steps.filter(\.metadata.isEnabled))
      var context = initialContext
      var outcomes: [Outcome] = []
      var terminalOutcome = Diagnostics.TerminalOutcome.completed
      for (index, step) in enabled.steps.enumerated() {
        try Task.checkCancellation()
        do {
          let tail = enabled.steps.dropFirst(index + 1)
          var current = enabled
          current.continuation = request.followedBy(tail)
          let continuation = request.followedBy(tail, overwriting: step.metadata.variableName)
          let result = try await dispatch(step, current, context, childRunner(lane, path, continuation))
          try Task.checkCancellation()
          context.apply(result, variable: step.metadata.variableName)
          outcomes.append(.succeeded(commandID: step.metadata.id, output: result.output))
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          try Task.checkCancellation()
          let childFailure = error as? SharedChildFailure<Snapshot>
          if let childFailure { context = childFailure.context }
          let cause = childFailure?.cause ?? error
          if policy == .delayAfterSuccessAndAbortOnFailure || failurePolicy(step, cause, lane) == .abort {
            guard forwardsPartialContext else { throw cause }

            throw sharedFailure(error, step: step, context: context, outcomes: outcomes)
          }
          outcomes.append(.failed(commandID: step.metadata.id, error: cause))
          terminalOutcome = .failed(stepID: step.metadata.id)
        }
        try Task.checkCancellation()
        // Ignore nonpositive or unrepresentable delays.
        let usesDelay = lane == .serial || policy == .delayAfterSuccessAndAbortOnFailure
        if usesDelay, let delay = step.metadata.delay, delay > 0, delay < Double(Int64.max) {
          try await sleep(.milliseconds(delay))
          try Task.checkCancellation()
        }
      }
      return Result(
        context: context, outcomes: outcomes,
        diagnostics: .init(workflowID: request.workflowID, terminalOutcome: terminalOutcome),
      )
    }

    private func childRunner(
      _ lane: Lane, _ ancestors: Set<String>, _ continuation: [Request<Payload>.Continuation],
    ) -> RunChild {
      RunChild { child, childContext, childPolicy in
        var child = child
        child.continuation = childContext.isShared ? continuation : nil
        return try await run(
          child, from: childContext.initial, lane: lane, policy: childPolicy, ancestors: ancestors,
          forwardsPartialContext: childContext.isShared,
        )
      }
    }

    private func sharedFailure(
      _ error: any Error, step: Step<Payload>, context: Context<Snapshot>, outcomes: [Outcome],
    ) -> SharedChildFailure<Snapshot> {
      let child = error as? SharedChildFailure<Snapshot>
      let completed = outcomes.compactMap { outcome -> String? in
        guard case let .succeeded(id, _) = outcome else { return nil }

        return id
      }
      return SharedChildFailure(
        context: context, cause: child?.cause ?? error,
        completedStepIDs: completed + (child?.completedStepIDs ?? []),
        failedStepID: child?.failedStepID ?? step.metadata.id,
      )
    }
  }
}

private extension WorkflowRuntime.Context {
  mutating func apply(_ result: WorkflowRuntime.CommandResult<Snapshot>, variable: String?) {
    snapshot = result.snapshot
    if let updated = result.variables { variables = updated }
    if let variable { variables[variable] = result.output }
  }
}
