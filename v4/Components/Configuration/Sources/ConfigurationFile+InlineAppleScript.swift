import Commands
import Foundation

public extension ConfigurationFile {
  static func isValidInlineAppleScriptSource(_ source: String) -> Bool {
    !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !source.utf8.contains(0)
  }

  mutating func setInlineAppleScript(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, source: String,
  ) throws {
    guard Self.isValidInlineAppleScriptSource(source) else {
      throw ConfigurationWriter.SaveError.invalidInlineAppleScriptSource
    }

    let workflow = try workflow(at: address)
    if let commandID {
      guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
            let (previous, savedSource) = workflow.commands[index].editableInlineAppleScript
      else { throw ConfigurationWriter.SaveError.unsupportedInlineAppleScript }
      guard !source.utf8.elementsEqual(savedSource.utf8) else { return }

      let row = workflow.commands[index]
      var command = previous
      command.source = .inline(source)
      try editWorkflow(at: address) {
        $0.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .script(command), legacyPayload: row.legacyPayload,
        )
      }
    } else {
      let row = workflow.commands.count == 1 ? workflow.commands.first : nil
      if let row, row.isEffectivelyEnabled, case let .uiElement(command) = row.content, command.isValid {
        throw ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow
      }

      let name = "Inline AppleScript"
      let command = Command.Script(
        kind: .appleScript(variant: .regular),
        source: .inline(source),
        meta: .init(name: name),
      )
      try editWorkflow(at: address) {
        $0.commands.append(.init(
          id: command.id, name: name, isEnabled: true, kind: "scriptCommand", content: .script(command),
        ))
      }
    }
    // Approval of the previous file does not approve new script source.
    requiresActivationReview = true
  }
}

public extension ConfigurationDocument.CommandRow {
  var reviewedAppleScriptFile: Command.Script? {
    guard kind == "scriptCommand", let legacyPayload, inlineShellRevision == nil,
          let command = try? JSONDecoder()
            .decode([String: Command.Script].self, from: Data(legacyPayload.source.utf8))["scriptCommand"],
          command.isSupportedAppleScriptFile, command.id == id, command.meta.isEnabled == (isEnabled ?? true),
          let encoded = try? JSONEncoder().encode(["scriptCommand": command]),
          (try? ConfigurationWriter.canRoundTrip(Data(legacyPayload.source.utf8), as: encoded)) == true
    else { return nil }

    switch content {
    case .unsupported: return command
    case let .script(saved) where saved == command: return command
    default: return nil
    }
  }

  var originalInlineAppleScript: Command.Script? {
    guard let legacyPayload, let (command, _) = editableInlineAppleScript,
          command.id == id, let encoded = try? JSONEncoder().encode(["scriptCommand": command]),
          (try? ConfigurationWriter.canRoundTrip(Data(legacyPayload.source.utf8), as: encoded)) == true
    else { return nil }

    return command
  }

  var editableInlineAppleScript: (command: Command.Script, source: String)? {
    guard !id.isEmpty, kind == nil || kind == "scriptCommand",
          case let .script(command) = content, command.isSupportedInlineAppleScript,
          case let .inline(source) = command.source,
          canRoundTripLegacyPayload("scriptCommand", as: Command.Script.self, accepting: \.isSupportedInlineAppleScript)
    else { return nil }

    return (command, source)
  }
}
