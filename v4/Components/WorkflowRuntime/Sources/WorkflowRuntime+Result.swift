public extension WorkflowRuntime {
  struct Result<Snapshot: Sendable>: Sendable {
    public let context: Context<Snapshot>
    public let outcomes: [Outcome]
    public let diagnostics: Diagnostics
  }

  struct Diagnostics: Sendable {
    public enum TerminalOutcome: Sendable, Equatable {
      case completed
      case failed(stepID: String)
      case cancelled
      case aborted
    }

    public let workflowID: String
    public let terminalOutcome: TerminalOutcome
  }
}
