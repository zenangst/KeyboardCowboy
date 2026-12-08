import Commands

public extension ConfigurationFile {
  mutating func appendDismissNotification(at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    let metadata = Command.Metadata(name: "Dismiss Notification")
    try editWorkflow(at: address) {
      $0.commands.append(.init(
        id: metadata.id, name: metadata.name, isEnabled: metadata.isEnabled,
        kind: "systemCommand", content: .dismissNotification(metadata),
      ))
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }
}
