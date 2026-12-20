import Commands
import Foundation

public extension ConfigurationFile {
  mutating func migrateLegacyShortcutTargets(using catalog: [(name: String, id: UUID)]) {
    let targets = Dictionary(grouping: catalog, by: \.name).mapValues { Set($0.map(\.id)) }
    for c in configurations.indices {
      for g in configurations[c].groups.indices {
        for w in configurations[c].groups[g].workflows.indices {
          for i in configurations[c].groups[g].workflows[w].commands.indices {
            let row = configurations[c].groups[g].workflows[w].commands[i]
            guard let name = row.legacyShortcutName, let ids = targets[name], ids.count == 1,
                  let id = ids.first, case let .shortcut(command) = row.content else { continue }

            configurations[c].groups[g].workflows[w].commands[i] = .init(
              id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
              content: .shortcut(.init(shortcutIdentifier: id.uuidString, meta: command.meta)),
              legacyPayload: row.legacyPayload,
            )
          }
        }
      }
    }
  }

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
    guard isEffectivelyEnabled, kind == "runShortcut", let payload = legacyPayload,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(payload.source.utf8)),
          let command = editableRunShortcut, let target = UUID(uuidString: command.shortcutIdentifier),
          command.meta.id == id, command.meta.variableName == nil,
          let archived = try? JSONDecoder()
            .decode([String: Command.Shortcut].self, from: Data(payload.source.utf8))["runShortcut"],
          archived.meta == command.meta, archived.isValid else { return nil }

    return target
  }

  var legacyShortcutName: String? {
    guard legacyPayload != nil, let command = editableRunShortcut,
          UUID(uuidString: command.shortcutIdentifier) == nil else { return nil }

    return command.shortcutIdentifier
  }
}
