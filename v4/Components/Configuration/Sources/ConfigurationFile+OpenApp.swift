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
}
