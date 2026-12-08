import ApplicationCatalog
import Commands

public extension ConfigurationFile {
  static let newOpenAppModifiers: [Command.Application.Modifier] = [.background, .onlyIfNotRunning]

  mutating func appendOpenApp(
    at address: ConfigurationWriter.WorkflowAddress, application: ApplicationCatalog.Application,
    modifiers: Set<Command.Application.Modifier>,
  ) throws {
    guard Command.Open.isBundleIdentifier(application.bundleIdentifier) else {
      throw ConfigurationWriter.SaveError.invalidOpenApplication
    }
    guard modifiers.isSubset(of: Self.newOpenAppModifiers) else {
      throw ConfigurationWriter.SaveError.invalidOpenAppModifiers
    }

    let workflow = try workflow(at: address)
    let name = "Open App"
    let command = Command.Application(
      name: name, application: application, modifiers: Self.newOpenAppModifiers.filter(modifiers.contains),
    )
    try editWorkflow(at: address) {
      $0.commands.append(.init(
        id: command.meta.id, name: name, isEnabled: true, kind: "applicationCommand", content: .application(command),
      ))
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  mutating func setOpenAppTarget(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String, application: ApplicationCatalog.Application,
  ) throws {
    try setOpenApp(at: address, commandID: commandID, application: application, modifiers: nil)
  }

  /// Replace the editable launch options when supplied, leaving other saved options intact.
  mutating func setOpenApp(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String, application: ApplicationCatalog.Application,
    modifiers: Set<Command.Application.Modifier>?,
  ) throws {
    let workflow = try workflow(at: address)
    guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
          var command = workflow.commands[index].editableOpenAppCommand
    else { throw ConfigurationWriter.SaveError.unsupportedOpenAppCommand }
    guard Command.Open.isBundleIdentifier(application.bundleIdentifier) else {
      throw ConfigurationWriter.SaveError.invalidOpenApplication
    }

    let updatedModifiers: Set<Command.Application.Modifier>
    if let modifiers {
      guard modifiers.isSubset(of: Self.newOpenAppModifiers) else {
        throw ConfigurationWriter.SaveError.invalidOpenAppModifiers
      }

      updatedModifiers = command.modifiers.subtracting(Self.newOpenAppModifiers).union(modifiers)
    } else {
      updatedModifiers = command.modifiers
    }
    guard command.application != application || command.modifiers != updatedModifiers else { return }

    if command.application != application { command.application = application }
    command.modifiers = updatedModifiers
    guard command.supportsManualExecution else { throw ConfigurationWriter.SaveError.invalidOpenAppModifiers }

    let row = workflow.commands[index]
    try editWorkflow(at: address) {
      $0.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
        content: .application(command), legacyPayload: row.legacyPayload,
      )
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }
}
