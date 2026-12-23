import Commands
import Foundation
import KeyCodeSystem
import Migration

extension ConfigurationFile {
  mutating func reconcileDisabledSiblings(previous: Self, layout: KeyCodeSystem.Layout.ShortcutLookup) throws {
    let owners = previous.approvedImportedKeyboardRoutes(layout: layout)
    guard configurations.count == 1 else { return }

    let before = self
    let modeIDs = legacyUserModeIDs[configurations[0].id] ?? []
    var changed = false
    for group in configurations[0].groups.indices {
      for index in configurations[0].groups[group].workflows.indices {
        let workflow = configurations[0].groups[group].workflows[index]
        let updated = if let owner = owners[workflow.id], owner == workflow.importedKeyboardRoute,
                         workflow.savedMenuBar != nil || owner.keyTap != nil {
          workflow.convertingDisabledSiblings
        } else {
          workflow.importingDisabledCommands(modeIDs: modeIDs)
        }
        guard let updated else { continue }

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
  func importingDisabledCommands(modeIDs: Set<String>) -> Self? {
    if !isEnabled { return importingDisabledLastKeyTemplate ?? importingDisabledInterpreter ?? importingDisabledPoint }
    if commands.count == 3, !hasExplicitActivation, let trigger,
       let hold = V3KeyboardBinding.holdDuration(Data(trigger.source.utf8)),
       ConfigurationFile.ImportedKeyboardRoute.ModeSwitch(self, ids: modeIDs, hold: hold) != nil {
      return importingInterpreter(at: 2, disabledStep: true)
    }

    // Only the dormant predicate converts. The missing mode still withholds this entire concurrent workflow.
    guard execution == "concurrent", !hasExplicitActivation, commands.count == 5,
          Set(commands.map(\.id)).count == commands.count, !commands.contains(where: \.hasConflictingIdentity),
          case .script = commands[0].content, commands[0].isEnabled == false,
          commands[1].isEnabled == false, let popup = commands[1].migratedButton(),
          let match = popup.editableUIElementButton, match.role == .popUpButton, match.property == .identifier,
          case .script = commands[2].content, commands[2].isEffectivelyEnabled,
          let mode = commands[3].editableUserMode, mode.action == .enable, modeIDs.contains(mode.modeID),
          commands[3].isEffectivelyEnabled, commands[4].isEnabled == false, commands[4].kind == "builtInCommand",
          case let .unresolvedUserMode(.disable, id, _, _, meta) = commands[4].content,
          !modeIDs.contains(id), !meta.isEnabled
    else { return nil }

    if let archive = commands[4].legacyPayload {
      let bytes = Data(archive.source.utf8)
      guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
            let saved = try? V3UserModeCommand.missingReference(bytes, modeIDs: modeIDs),
            saved.action == "disable", saved.modeID.utf8.elementsEqual(id.utf8), saved.metadata == meta
      else { return nil }
    }

    var copy = self
    copy.commands[1] = popup
    return copy
  }

  private var importingDisabledPoint: Self? {
    guard hasDisabledPointHandoff, let row = commands.last, row.migrationReview == nil,
          row.inlineShellRevision == nil, row.keyboardScriptDigest == nil,
          let saved = row.archivedCommand("mouseCommand", as: Command.Mouse.self)
    else { return nil }

    let point = ConfigurationDocument.CommandRow(
      id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .mouse(saved),
    )
    guard point.isDisabledCustomPoint else { return nil }

    switch row.content {
    case .unsupported: break

    case let .mouse(current):
      guard current == saved, current.meta.name.utf8.elementsEqual(saved.meta.name.utf8) else { return nil }

    default: return nil
    }
    var copy = self
    copy.commands[3] = point
    return copy
  }

  var hasDisabledPointHandoff: Bool {
    guard !isEnabled, hasManualUIContext, execution == "serial", commands.count == 4,
          Set(commands.map(\.id)).count == 4, commands.prefix(3).allSatisfy(\.isEffectivelyEnabled),
          commands[0].isButtonChainMenu, commands[2].isSingleLayoutKey else { return false }

    let ax = commands[1]
    let match: Command.UIElement? = if case .unsupported = ax.content {
      ConfigurationReader.retainedUIElement(ax)
    } else {
      ax.editableUIElementButton ?? ax.migratedButton()?.editableUIElementButton
    }
    return match?.role == .wildcard && match?.property == .identifier
  }

  var importingDisabledInterpreter: Self? {
    guard !isEnabled, !hasExplicitActivation, execution == "serial", commands.count == 1 else { return nil }

    return importingInterpreter(at: 0, disabledStep: false)
  }

  private func importingInterpreter(at index: Int, disabledStep: Bool) -> Self? {
    let row = commands[index]
    guard row.kind == "scriptCommand", case .unsupported = row.content,
          row.isEnabled == !disabledStep, !row.id.isEmpty, row.migrationReview == nil, row.inlineShellRevision == nil,
          row.keyboardScriptDigest == nil, var script = row.archivedCommand("scriptCommand", as: Command.Script.self),
          script.meta.id == row.id, script.meta.isEnabled == !disabledStep, script.meta.variableName == nil,
          script.meta.delay == nil, script.shellExecution == nil, script.kind == .shellScript,
          case let .inline(source) = script.source,
          ConfigurationFile.isFileInterpreterSource(source, disabledStep: disabledStep)
    else { return nil }

    script.shellExecution = .fileInterpreter
    var copy = self
    copy.commands[index] = .init(
      id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .script(script),
    )
    return copy
  }

  var importingDisabledLastKeyTemplate: Self? {
    guard !isEnabled, !hasExplicitActivation, execution == "serial",
          commands.count == 3, Set(commands.map(\.id)).count == 3,
          commands[0].editableTextInsertion != nil, commands[0].legacyPayload == nil, commands[0].isEffectivelyEnabled,
          commands[1].isNativeKeyboardOutput, commands[1].isEnabled == false,
          let template = commands[2].disabledLastKeyTemplate else { return nil }

    var copy = self
    copy.commands[2] = template
    return copy
  }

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
  var disabledLastKeyTemplate: Self? {
    guard kind == "scriptCommand", case .unsupported = content, isEnabled == false, !id.isEmpty,
          !hasConflictingIdentity, migrationReview == nil, inlineShellRevision == nil,
          keyboardScriptDigest == nil, let legacyPayload else { return nil }

    let bytes = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let script = try? V3ShellCommand.disabledLastKeyTemplate(bytes), script.meta.id == id,
          case let .inline(source) = script.source, ConfigurationFile.templateKind(source) == .lastKeyTemplate
    else { return nil }

    return .init(id: id, name: name, isEnabled: false, kind: kind, content: .script(script))
  }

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
