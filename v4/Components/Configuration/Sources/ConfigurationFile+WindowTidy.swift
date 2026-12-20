import Commands
import Foundation

extension ConfigurationDocument.Workflow {
  var originalWindowTidy: Command.WindowTidy? {
    guard execution == "serial", legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled,
          let archive = row.legacyPayload,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(archive.source.utf8)),
          row.kind == "bundledCommand", !row.id.isEmpty, case let .windowTidy(command) = row.content,
          !command.rules.isEmpty, command.rules.allSatisfy(\.isValid), command.meta.id == row.id,
          command.meta.delay == nil, command.meta.notification == nil, command.meta.variableName == nil,
          row.canRoundTripLegacyPayload("bundledCommand", as: LegacyWindowTidy.self, accepting: {
            switch $0.kind {
            case let .tidy(saved): saved.rules == command.rules && $0.meta == command.meta
            }
          }) else { return nil }

    return command
  }
}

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
