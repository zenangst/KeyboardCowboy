import Commands

public extension ConfigurationFile {
  mutating func setMouseClick(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, kind: Command.Mouse.Kind,
  ) throws {
    let command = Command.Mouse(kind: kind, meta: .init(name: "Mouse Click"))
    guard command.isSupportedSavedLeftClick else { throw ConfigurationWriter.SaveError.unsupportedMouseClick }

    var needsReview = false
    try editWorkflow(at: address) { workflow in
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
              var existing = workflow.commands[index].editableMouseClick
        else { throw ConfigurationWriter.SaveError.unsupportedMouseClick }
        guard existing.kind != kind else { return }

        let row = workflow.commands[index]
        existing.kind = kind
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .mouse(existing), legacyPayload: row.legacyPayload,
        )
      } else {
        workflow.commands.append(.init(
          id: command.meta.id, name: command.meta.name, isEnabled: command.meta.isEnabled,
          kind: "mouseCommand", content: .mouse(command),
        ))
      }
      needsReview = workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableMouseClick: Command.Mouse? {
    guard !id.isEmpty, kind == nil || kind == "mouseCommand",
          case let .mouse(command) = content, command.isSupportedSavedLeftClick,
          canRoundTripLegacyPayload("mouseCommand", as: Command.Mouse.self, accepting: \.isSupportedSavedLeftClick)
    else { return nil }

    return command
  }
}
