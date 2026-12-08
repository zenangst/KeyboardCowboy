import Commands

public extension ConfigurationFile {
  mutating func appendActivateLastApplication(at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    let metadata = Command.Metadata(name: "Activate Last Application")
    try editWorkflow(at: address) {
      $0.commands.append(.init(
        id: metadata.id, name: metadata.name, isEnabled: metadata.isEnabled, kind: "systemCommand",
        content: .activateLastApplication(metadata),
      ))
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }
}
