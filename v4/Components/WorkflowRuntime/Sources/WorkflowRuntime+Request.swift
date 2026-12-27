public extension WorkflowRuntime {
  struct Request<Payload: Sendable>: Sendable {
    public let workflowID: String
    public let origin: Origin
    public let steps: [Step<Payload>]

    public struct Continuation: Sendable {
      /// The calling step writes this variable before its remaining steps run.
      public let overwrittenVariable: String?
      public let steps: ArraySlice<Step<Payload>>
    }

    /// The exact undispatched suffix while executing, including shared callers.
    public internal(set) var continuation: [Continuation]?

    public init(workflowID: String, origin: Origin, steps: [Step<Payload>]) {
      self.workflowID = workflowID
      self.origin = origin
      self.steps = steps
    }

    func followedBy(_ steps: ArraySlice<Step<Payload>>, overwriting variable: String? = nil) -> [Continuation] {
      let outer = continuation ?? []
      guard !steps.isEmpty || variable != nil else { return outer }

      return [.init(overwrittenVariable: variable, steps: steps)] + outer
    }
  }
}
