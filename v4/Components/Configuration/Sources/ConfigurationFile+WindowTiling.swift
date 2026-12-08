import Commands

public extension ConfigurationFile {
  mutating func setWindowTiling(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, kind: Command.WindowTiling.Kind,
  ) throws {
    let workflow = try workflow(at: address)
    if let commandID {
      guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
            var command = workflow.commands[index].editableWindowTiling
      else { throw ConfigurationWriter.SaveError.unsupportedWindowTiling }
      guard command.kind != kind else { return }

      let row = workflow.commands[index]
      command.kind = kind
      try editWorkflow(at: address) {
        $0.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .windowTiling(command), legacyPayload: row.legacyPayload,
        )
      }
    } else {
      let name = "Window Tiling"
      let command = Command.WindowTiling(kind: kind, meta: .init(name: name))
      try editWorkflow(at: address) {
        $0.commands.append(.init(
          id: command.meta.id, name: name, isEnabled: command.meta.isEnabled, kind: "windowTilingCommand",
          content: .windowTiling(command),
        ))
      }
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableWindowTiling: Command.WindowTiling? {
    guard !id.isEmpty, kind == nil || kind == "windowTilingCommand",
          case let .windowTiling(command) = content,
          canRoundTripLegacyPayload("windowTilingCommand", as: Command.WindowTiling.self)
    else { return nil }

    return command
  }
}
