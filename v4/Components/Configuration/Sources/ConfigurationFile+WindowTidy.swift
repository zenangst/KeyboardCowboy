import Commands

public extension ConfigurationFile {
  mutating func setWindowTidy(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, rules: [Command.WindowTidy.Rule],
  ) throws {
    guard rules.allSatisfy(\.isValid) else { throw ConfigurationWriter.SaveError.invalidWindowTidyRules }

    var needsReview = false
    try editWorkflow(at: address) { workflow in
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
              let previous = workflow.commands[index].editableWindowTidy
        else { throw ConfigurationWriter.SaveError.unsupportedWindowTidy }
        guard previous.rules != rules else { return }

        let row = workflow.commands[index]
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .windowTidy(.init(rules: rules, meta: previous.meta)), legacyPayload: row.legacyPayload,
        )
      } else {
        let name = "Tidy Windows"
        let command = Command.WindowTidy(rules: rules, meta: .init(name: name))
        workflow.commands.append(.init(
          id: command.meta.id, name: name, isEnabled: true, kind: "bundledCommand", content: .windowTidy(command),
        ))
      }
      needsReview = workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableWindowTidy: Command.WindowTidy? {
    guard !id.isEmpty, kind == nil || kind == "bundledCommand",
          case let .windowTidy(command) = content, command.rules.allSatisfy(\.isValid),
          canRoundTripLegacyPayload("bundledCommand", as: LegacyWindowTidy.self)
    else { return nil }

    return command
  }
}

private struct LegacyWindowTidy: Codable {
  enum Kind: Codable {
    struct Tidy: Codable {
      let id: String
      let rules: [Command.WindowTidy.Rule]
    }

    case tidy(command: Tidy)
  }

  let kind: Kind
  let meta: Command.Metadata
}
