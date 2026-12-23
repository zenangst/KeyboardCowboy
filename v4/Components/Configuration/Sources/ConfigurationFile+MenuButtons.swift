import Commands

public extension ConfigurationFile {
  static func isPinnedUIChain(_ rows: [ConfigurationDocument.CommandRow]) -> Bool {
    isMenuButtonChain(rows) || isPinnedTextChain(rows) || isKeyElementChain(rows) || isFinalKeyChain(rows) ||
      isMenuSelectionChain(rows)
  }

  static func canAppendKeyElement(to rows: [ConfigurationDocument.CommandRow]) -> Bool {
    rows.count == 1 && rows[0].isEffectivelyEnabled && rows[0].isSingleLayoutKey
  }

  static func isKeyElementChain(_ rows: [ConfigurationDocument.CommandRow]) -> Bool {
    guard rows.count == 2, rows[0].id != rows[1].id, rows[0].isSingleLayoutKey,
          let element = rows[1].editableUIElementButton else { return false }

    return element.role == .wildcard && element.property == .identifier && element.predicateID?.isEmpty == false &&
      element.meta.delay == nil && element.meta.notification == nil && element.meta.variableName == nil
  }

  static func canAppendMenuButtons(to commands: [ConfigurationDocument.CommandRow]) -> Bool {
    commands.count == 1 && commands[0].isEffectivelyEnabled && commands[0].isButtonChainMenu
  }

  mutating func appendMenuButtons(
    at address: ConfigurationWriter.WorkflowAddress, first: String, second: String,
  ) throws {
    guard Command.UIElement.isValidMatchValue(first), Command.UIElement.isValidMatchValue(second)
    else { throw ConfigurationWriter.SaveError.invalidUIElementMatch }

    try editWorkflow(at: address) { workflow in
      guard Self.canAppendMenuButtons(to: workflow.commands), workflow.hasManualUIContext
      else { throw ConfigurationWriter.SaveError.unsupportedUIElementButton }

      workflow.execution = "serial"
      for title in [first, second] {
        workflow.commands.append(.chainElement(title, role: .button, property: .title))
      }
    }
    requiresActivationReview = true
  }

  static func isMenuButtonChain(_ rows: [ConfigurationDocument.CommandRow]) -> Bool {
    guard rows.count == 3, rows[0].isButtonChainMenu, Set(rows.map(\.id)).count == 3,
          rows[1].editableUIElementButton?.predicateID != rows[2].editableUIElementButton?.predicateID
    else { return false }

    return rows.dropFirst().allSatisfy { row in
      guard let button = row.editableUIElementButton else { return false }

      return button.role == .button && button.property == .title && button.predicateID?.isEmpty == false &&
        button.meta.delay == nil && button.meta.notification == nil && button.meta.variableName == nil
    }
  }
}

extension ConfigurationDocument.CommandRow {
  var isSingleLayoutKey: Bool {
    guard legacyPayload == nil, !hasConflictingIdentity, let key = editableKeyboardSequence,
          let playback = key.layoutPlayback else { return false }

    return playback.keys.count == 1 && playback.iterations == 1 && (0 ... 1000).contains(key.meta.delay ?? 0) &&
      key.meta.notification == nil && key.meta.variableName == nil
  }

  var isButtonChainMenu: Bool {
    guard legacyPayload == nil, !hasConflictingIdentity, let menu = editableMenuBarCommand else { return false }

    return menu.application == nil && menu.namedPath != nil && menu.meta.delay == nil &&
      menu.meta.notification == nil && menu.meta.variableName == nil
  }
}

extension ConfigurationDocument.Workflow {
  var hasManualUIContext: Bool {
    !hasExplicitActivation && reviewedQuoteLayerTap == nil && reviewedLayoutConversion == nil &&
      legacyFields == nil && metadata == nil && keyboardShortcuts == nil
  }

  var hasPinnedUIChain: Bool { ConfigurationFile.isPinnedUIChain(commands) }

  func allowsPinnedChain(_ rows: [ConfigurationDocument.CommandRow]) -> Bool {
    if ConfigurationFile.isMenuSelectionChain(rows) {
      // Only the five UI effects belong to the plan. Never authorize a surrounding script.
      return hasManualUIContext && execution == "serial" && rows.allSatisfy { row in
        if case .script = row.content { return !row.isEffectivelyEnabled }
        return row.isEffectivelyEnabled
      }
    }
    return allowsPinnedInput && (execution == "serial" || ConfigurationFile.isPinnedTextChain(rows) ||
      ConfigurationFile.isFinalKeyChain(rows))
  }
}
