import Commands
import Foundation
import KeyCodeSystem
import Migration

extension ConfigurationFile {
  mutating func reconcileDisabledSiblings(previous: Self, layout: KeyCodeSystem.Layout.ShortcutLookup) throws {
    let owners = previous.approvedImportedKeyboardRoutes(layout: layout)
    guard !owners.isEmpty, configurations.count == 1 else { return }

    let before = self
    var changed = false
    for group in configurations[0].groups.indices {
      for index in configurations[0].groups[group].workflows.indices {
        let workflow = configurations[0].groups[group].workflows[index]
        guard let owner = owners[workflow.id], owner == workflow.importedKeyboardRoute,
              workflow.savedMenuBar != nil || owner.keyTap != nil,
              let updated = workflow.convertingDisabledSiblings else { continue }

        configurations[0].groups[group].workflows[index] = updated
        changed = true
      }
    }
    guard changed else { return }

    requiresActivationReview = true
    try before.verifyClaimPeers(in: self, excluding: [], layout: layout)
  }
}

extension ConfigurationDocument.Workflow {
  var importingDisabledSelectionTemplate: Self? {
    guard commands.count == 3, commands[0].kind == "scriptCommand",
          commands[1].isNativeKeyboardOutput, commands[1].isEffectivelyEnabled,
          case let .keyboardSequence(sequence) = commands[1].content,
          let playback = sequence.layoutPlayback, playback.iterations == 1, playback.keys.count == 1,
          commands[2].editableTextInsertion != nil, commands[2].legacyPayload == nil,
          let copy = convertingDisabledSiblings,
          copy.commands[0].editableShellSource?.command.shellExecution == .selectionTemplate
    else { return nil }

    return copy
  }

  var convertingDisabledSiblings: Self? {
    guard execution == "serial", commands.count(where: \.isEffectivelyEnabled) == 1,
          commands.contains(where: { $0.legacyPayload != nil }),
          Set(commands.map(\.id)).count == commands.count else { return nil }

    var copy = self
    for index in commands.indices where commands[index].legacyPayload != nil {
      guard let row = commands[index].disabledNativeSibling else { return nil }

      copy.commands[index] = row
    }
    if copy.commands.contains(where: { $0.editableUIElementButton != nil }),
       !ConfigurationFile.canEditUIElements(in: copy.commands) { return nil }
    // A formerly opaque disabled match must not turn the active menu into a history destination.
    if !hasOnlyRepeatableCommands, copy.hasOnlyRepeatableCommands { copy.preventsReplay = true }
    return copy
  }
}

private extension ConfigurationDocument.CommandRow {
  var disabledNativeSibling: Self? {
    guard isEnabled == false, !id.isEmpty, !hasConflictingIdentity, migrationReview == nil,
          inlineShellRevision == nil, keyboardScriptDigest == nil, let legacyPayload else { return nil }

    let bytes = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes) else { return nil }

    let native: Content
    switch (kind, content) {
    case ("uiElementCommand", .uiElement):
      return migratedButton(allowDisabledRow: true)
    case ("uiElementCommand", .unsupported):
      guard let saved = try? V3UIElementCommand.exactMatch(bytes), saved.meta.id == id else { return nil }

      native = .uiElement(saved)
    case ("scriptCommand", .unsupported):
      if let template = try? V3ShellCommand.disabledSelectionTemplate(bytes), template.meta.id == id,
         case let .inline(source) = template.source, ConfigurationFile.isSelectionTemplate(source) {
        native = .script(template)
      } else {
        guard var script = Self.retainedLiteralInlineShell(legacyPayload), script.meta.id == id,
              case let .inline(source) = script.source else { return nil }

        script.shellExecution = Command.Script.legacyDirectInlineArguments(source) == nil ? .shell : .direct
        native = .script(script)
      }
    default: return nil
    }
    return .init(id: id, name: name, isEnabled: false, kind: kind, content: native)
  }
}
