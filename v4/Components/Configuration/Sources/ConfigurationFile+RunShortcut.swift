import Commands
import Foundation
import Migration

public extension ConfigurationFile {
  mutating func setRunShortcut(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, shortcutIdentifier: String,
    variableName: String,
  ) throws {
    var needsReview = false
    try editWorkflow(at: address) { workflow in
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
              let previous = workflow.commands[index].editableRunShortcut
        else { throw ConfigurationWriter.SaveError.unsupportedRunShortcut }

        let targetChanged = shortcutIdentifier != previous.shortcutIdentifier
        let variableChanged = variableName != (previous.variableName ?? "")
        guard targetChanged || variableChanged else { return }
        guard !targetChanged || UUID(uuidString: shortcutIdentifier) != nil else {
          throw ConfigurationWriter.SaveError.invalidShortcutIdentifier
        }

        var command = Command.Shortcut(shortcutIdentifier: shortcutIdentifier, meta: previous.meta)
        if variableChanged { command.variableName = variableName }
        let row = workflow.commands[index]
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .shortcut(command), legacyPayload: row.legacyPayload,
        )
      } else {
        guard UUID(uuidString: shortcutIdentifier) != nil else {
          throw ConfigurationWriter.SaveError.invalidShortcutIdentifier
        }

        let name = "Run Shortcut"
        var command = Command.Shortcut(shortcutIdentifier: shortcutIdentifier, meta: .init(name: name))
        command.variableName = variableName
        workflow.commands.append(.init(
          id: command.id, name: name, isEnabled: true, kind: "runShortcut", content: .shortcut(command),
        ))
      }
      needsReview = workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }
}

extension ConfigurationDocument.CommandRow {
  var keyboardShortcutTarget: UUID? {
    guard isEffectivelyEnabled, kind == "runShortcut",
          let command = editableRunShortcut, let target = UUID(uuidString: command.shortcutIdentifier),
          command.meta.id == id, command.meta.variableName == nil else { return nil }

    if let legacyPayload {
      guard let archived = try? V3ShortcutCommand.archivedShortcut(legacyPayload.source),
            archived.meta == command.meta else { return nil }
    }
    return target
  }
}
