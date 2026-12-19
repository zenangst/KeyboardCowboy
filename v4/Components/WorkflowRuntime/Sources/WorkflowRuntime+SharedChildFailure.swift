public extension WorkflowRuntime {
  /// Carries completed updates when a shared child aborts.
  /// If rethrown by the dispatcher, the parent applies the context
  /// before classifying the original error. Cancellation is never wrapped.
  struct SharedChildFailure<Snapshot: Sendable>: Error {
    public let context: Context<Snapshot>
    public let cause: any Error
    public let completedStepIDs: [String]
    public let failedStepID: String
  }
}
