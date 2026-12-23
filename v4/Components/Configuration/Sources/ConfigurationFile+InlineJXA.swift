import Commands
import Foundation
import Migration

public extension ConfigurationFile {
  static func isValidInlineJXASource(_ source: String) -> Bool {
    !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !source.utf8.contains(0)
  }

  mutating func setInlineJXA(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, source: String,
  ) throws {
    guard Self.isValidInlineJXASource(source) else { throw ConfigurationWriter.SaveError.unsupportedSource }

    let workflow = try workflow(at: address)
    if let commandID {
      guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
            let previous = workflow.commands[index].editableInlineJXA,
            case var .script(command) = workflow.commands[index].content
      else { throw ConfigurationWriter.SaveError.commandNotFound }
      guard !previous.utf8.elementsEqual(source.utf8) else { return }

      let row = workflow.commands[index]
      command.source = .inline(source)
      try editWorkflow(at: address) {
        $0.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .script(command),
          inlineShellRevision: UUID(),
        )
      }
    } else {
      if workflow.commands.count == 1, let row = workflow.commands.first, row.isEffectivelyEnabled,
         case let .uiElement(button) = row.content, button.isValid {
        throw ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow
      }
      let name = "Inline JavaScript for Automation (JXA)"
      let command = Command.Script(kind: .appleScript(variant: .jxa), source: .inline(source), meta: .init(name: name))
      try editWorkflow(at: address) {
        $0.commands.append(.init(
          id: command.id, name: name, isEnabled: true, kind: "scriptCommand", content: .script(command),
          inlineShellRevision: UUID(),
        ))
      }
    }
    requiresActivationReview = true
  }
}

public extension ConfigurationDocument.CommandRow {
  internal var migratedInlineJXA: Self? {
    guard case .unsupported = content, let legacyPayload, inlineShellRevision == nil, keyboardScriptDigest == nil
    else { return nil }

    let bytes = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let script = try? V3AppleScript.inline(bytes, variant: .jxa), script.id == id,
          script.meta.isEnabled == (isEnabled ?? true) else { return nil }

    return .init(
      id: id, name: name, isEnabled: isEnabled, kind: kind, content: .script(script), inlineShellRevision: UUID(),
    )
  }

  var editableInlineJXA: String? {
    guard !id.isEmpty, kind == "scriptCommand", legacyPayload == nil, inlineShellRevision != nil,
          keyboardScriptDigest == nil,
          case let .script(script) = content, script.id == id, script.kind == .appleScript(variant: .jxa),
          script.shellExecution == nil, case let .inline(source) = script.source,
          ConfigurationFile.isValidInlineJXASource(source)
    else { return nil }

    return source
  }
}
