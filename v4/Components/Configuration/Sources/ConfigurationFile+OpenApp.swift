import ApplicationCatalog
import Commands

public extension ConfigurationFile {
  static let newOpenAppModifiers: [Command.Application.Modifier] = [
    .background, .onlyIfNotRunning, .hidden, .switchSpace, .waitForAppToLaunch,
  ]

  mutating func appendOpenApp(
    at address: ConfigurationWriter.WorkflowAddress, application: ApplicationCatalog.Application,
    modifiers: Set<Command.Application.Modifier>,
  ) throws {
    try setApplicationCommand(
      at: address,
      commandID: nil,
      action: .open,
      application: application,
      modifiers: modifiers,
    )
  }

  mutating func setOpenAppTarget(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String, application: ApplicationCatalog.Application,
  ) throws {
    try setOpenApp(at: address, commandID: commandID, application: application, modifiers: nil)
  }

  /// Replace the launch options when supplied.
  mutating func setOpenApp(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String, application: ApplicationCatalog.Application,
    modifiers: Set<Command.Application.Modifier>?,
  ) throws {
    try setApplicationCommand(
      at: address,
      commandID: commandID,
      action: .open,
      application: application,
      modifiers: modifiers,
    )
  }

  /// Append an application command, or update the target and options on an existing command of the same action.
  mutating func setApplicationCommand(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, action: Command.Application.Action,
    application: ApplicationCatalog.Application, modifiers: Set<Command.Application.Modifier>? = nil,
  ) throws {
    let unsupported: ConfigurationWriter
      .SaveError = action == .open ? .unsupportedOpenAppCommand : .unsupportedApplicationCommand
    let invalidOptions: ConfigurationWriter.SaveError = action == .open ? .invalidOpenAppModifiers : unsupported
    guard Command.Open.isBundleIdentifier(application.bundleIdentifier) else {
      throw ConfigurationWriter.SaveError.invalidOpenApplication
    }

    var needsReview = false
    try editWorkflow(at: address) { workflow in
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
              var command = workflow.commands[index].editableApplicationCommand, command.action == action
        else { throw unsupported }

        let updatedModifiers = modifiers ?? command.modifiers
        guard command.application != application || command.modifiers != updatedModifiers else { return }

        if command.application != application { command.application = application }
        command.modifiers = updatedModifiers
        guard command.supportsManualExecution else { throw invalidOptions }

        let row = workflow.commands[index]
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .application(command), legacyPayload: row.legacyPayload,
        )
      } else {
        let command = Command.Application(
          name: "\(action.displayValue) App", action: action, application: application,
          modifiers: Array(modifiers ?? []),
        )
        guard command.supportsManualExecution else { throw invalidOptions }

        workflow.commands.append(.init(
          id: command.meta.id, name: command.meta.name, isEnabled: true, kind: "applicationCommand",
          content: .application(command),
        ))
      }
      needsReview = workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }
}
