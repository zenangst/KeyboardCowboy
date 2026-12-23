import Commands
import Foundation
import Migration

extension ConfigurationDocument.CommandRow {
  var hasUnresolvedScriptDependency: Bool {
    switch content {
    case .selectionProducer, .outputJXA: true
    default: false
    }
  }

  func selectionOutput(consumerID: String) -> String? {
    if case let .selectionProducer(script, target) = content, target == consumerID { return script.meta.variableName }
    guard case .unsupported = content, let legacyPayload else { return nil }

    let data = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data) else { return nil }

    return V3CommandEnvelope.scriptOutputName(data)
  }
}

extension ConfigurationDocument.Workflow {
  @discardableResult
  mutating func migrateScriptDependency() -> Bool {
    guard execution == "serial", !hasExplicitActivation, (3 ... 4).contains(commands.count),
          commands[0].kind == "scriptCommand", commands[0].isEffectivelyEnabled,
          commands[1].isEffectivelyEnabled, commands.allSatisfy({ !$0.id.isEmpty && !$0.hasConflictingIdentity }),
          Set(commands.map(\.id)).count == commands.count else { return false }

    let index = commands[1].kind == "scriptCommand" ? 1 : 0
    let row = commands[index]
    guard case .unsupported = row.content, let payload = row.legacyPayload, row.migrationReview == nil,
          row.inlineShellRevision == nil, row.keyboardScriptDigest == nil else { return false }

    let bytes = Data(payload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes) else { return false }

    let content: ConfigurationDocument.CommandRow.Content
    if index == 0 {
      guard commands[1].editableMenuBarCommand != nil || commands[1].isNativeKeyboardOutput,
            commands.count == 3 || (commands[3].isNativeKeyboardOutput && !commands[3].isEffectivelyEnabled),
            commands[2].isEffectivelyEnabled, let insertion = commands[2].editableTextInsertion,
            insertion.mode == .instant, insertion.actions.isEmpty,
            let script = try? V3ShellCommand.selectionProducer(bytes), script.id == row.id,
            let name = script.meta.variableName, name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil,
            commands[1].content.commandMetadata?.variableName != name,
            Command.ContextVariable.referenced(in: insertion.input).isEmpty,
            insertion.input.utf8.elementsEqual(("$" + name).utf8) else { return false }

      content = .selectionProducer(script, consumerID: commands[2].id)
    } else {
      guard commands.count == 3, !commands[2].isEffectivelyEnabled, commands[2].editableAppleScriptPath != nil,
            let producer = commands[0].nativeShell, let name = producer.meta.variableName,
            let script = try? V3AppleScript.outputJXA(bytes, variable: name), script.id == row.id else { return false }

      content = .outputJXA(script, producerID: commands[0].id, variable: name)
    }
    commands[index] = .init(id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: content)
    return true
  }
}
