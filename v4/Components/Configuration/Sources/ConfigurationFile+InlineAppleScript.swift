import Commands
import Foundation
import Migration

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
  internal var migratedInlineAppleScript: Self? {
    guard let legacyPayload, inlineShellRevision == nil, keyboardScriptDigest == nil,
          case let .script(current) = content, current.isSupportedInlineAppleScript, current.shellExecution == nil,
          preservesSavedNotification(current.meta, kind: "scriptCommand"),
          let saved = try? V3AppleScript.inline(Data(legacyPayload.source.utf8)), saved.id == id
    else { return nil }

    // Only a previously eligible, byte-identical command can propose a keyboard binding.
    let digest = originalInlineAppleScript.flatMap(Self.scriptDigest)
    return .init(
      id: id, name: name, isEnabled: isEnabled, kind: kind, content: content, keyboardScriptDigest: digest,
    )
  }

  var originalInlineAppleScript: Command.Script? {
    guard let (command, _) = editableInlineAppleScript, command.id == id else { return nil }
    guard let legacyPayload else {
      guard let keyboardScriptDigest, inlineShellRevision == nil, command.shellExecution == nil,
            keyboardScriptDigest == Self.scriptDigest(command) else { return nil }

      return command
    }
    guard let encoded = try? JSONEncoder().encode(["scriptCommand": command]),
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
