import Commands

public extension ConfigurationFile {
  enum NotificationAction: String, CaseIterable, Sendable {
    case open = "Open Notification"
    case details = "Open Notification Details"
    case dismiss = "Dismiss Notification"
  }

  mutating func appendDismissNotification(at address: ConfigurationWriter.WorkflowAddress) throws {
    try appendNotification(at: address, action: .dismiss)
  }

  mutating func appendNotification(at address: ConfigurationWriter.WorkflowAddress, action: NotificationAction) throws {
    let workflow = try workflow(at: address)
    let metadata = Command.Metadata(name: action.rawValue)
    let content: ConfigurationDocument.CommandRow.Content = switch action {
    case .open: .openNotification(metadata)
    case .details: .openNotificationDetails(metadata)
    case .dismiss: .dismissNotification(metadata)
    }
    try editWorkflow(at: address) {
      $0.commands.append(.init(
        id: metadata.id, name: metadata.name, isEnabled: metadata.isEnabled,
        kind: "systemCommand", content: content,
      ))
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }
}
