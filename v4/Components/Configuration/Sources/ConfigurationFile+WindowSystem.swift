import Commands

public extension ConfigurationFile {
  mutating func setWindowSystem(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, kind: Command.WindowSystem.Kind,
  ) throws {
    var needsReview = false
    try editWorkflow(at: address) { workflow in
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
              let previous = workflow.commands[index].editableWindowSystem
        else { throw ConfigurationWriter.SaveError.unsupportedWindowSystem }
        guard previous.kind != kind else { return }

        let row = workflow.commands[index]
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .windowSystem(.init(kind: kind, meta: previous.meta)), legacyPayload: row.legacyPayload,
        )
      } else {
        let name = "Window System"
        let command = Command.WindowSystem(kind: kind, meta: .init(name: name))
        workflow.commands.append(.init(
          id: command.meta.id, name: name, isEnabled: true, kind: "systemCommand", content: .windowSystem(command),
        ))
      }
      needsReview = workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableWindowSystem: Command.WindowSystem? {
    guard !id.isEmpty, kind == nil || kind == "systemCommand",
          case let .windowSystem(command) = content,
          canRoundTripLegacyPayload("systemCommand", as: Command.WindowSystem.self)
    else { return nil }

    return command
  }
}
