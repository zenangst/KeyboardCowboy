import Commands
import Foundation
import Migration

extension ConfigurationDocument.Workflow {
  var originalWindowTidy: Command.WindowTidy? {
    guard execution == "serial", legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled,
          row.kind == "bundledCommand", !row.hasConflictingIdentity, !row.id.isEmpty,
          case let .windowTidy(command) = row.content, command.rules.allSatisfy(\.isValid),
          !command.rules.isEmpty, command.meta.delay == nil, command.meta.notification == nil,
          command.meta.variableName == nil else { return nil }

    if row.legacyPayload != nil {
      guard let saved = row.archivedTidy, saved.rules == command.rules, saved.meta == command.meta,
            command.planID == nil || command.planID == saved.planID else { return nil }
    } else if command.planID?.isEmpty != false {
      return nil
    }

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
          content: .windowTidy(.init(planID: previous.planID, rules: rules, meta: previous.meta)),
          legacyPayload: row.legacyPayload,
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
          command.planID?.isEmpty != true, legacyPayload == nil || archivedTidy != nil
    else { return nil }

    return command
  }
}

extension ConfigurationDocument.CommandRow {
  var archivedTidy: Command.WindowTidy? {
    guard let legacyPayload else { return nil }

    let source = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: source),
          let envelope = try? JSONSerialization.jsonObject(with: source) as? [String: Any], envelope.count == 1,
          let fields = envelope["bundledCommand"] as? [String: Any] else { return nil }

    return try? V3WindowTidy.convert(fields)
  }
}
