import Commands

public extension ConfigurationFile {
  func checkRepeatLastWorkflowEligibility(at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    guard !workflow.id.isEmpty, workflowIDCounts[workflow.id] == 1 else {
      throw ConfigurationWriter.SaveError.workflowNotFound
    }
    guard workflow.commands.isEmpty else {
      throw ConfigurationWriter.SaveError.repeatLastWorkflowRequiresEmptyWorkflow
    }
  }

  mutating func appendRepeatLastWorkflow(at address: ConfigurationWriter.WorkflowAddress) throws {
    try checkRepeatLastWorkflowEligibility(at: address)
    let metadata = Command.Metadata(name: "Repeat Last Workflow")
    var needsReview = false
    try editWorkflow(at: address) { workflow in
      workflow.commands.append(.init(
        id: metadata.id, name: metadata.name, isEnabled: true, kind: "repeatLastWorkflow",
        content: .repeatLastWorkflow(metadata),
      ))
      needsReview = workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }
}
