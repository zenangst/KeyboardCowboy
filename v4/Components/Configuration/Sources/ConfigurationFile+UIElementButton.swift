import Commands
import Foundation
import Migration

public extension ConfigurationFile {
  static func canAppendUIElement(to commands: [ConfigurationDocument.CommandRow]) -> Bool {
    if isPinnedUIChain(commands) { return false }
    if canAppendKeyElement(to: commands) || (commands.count == 1 && commands[0].isHandoffMenu) { return true }

    guard let first = commands.first else { return true }
    guard let button = first.editableUIElementButton else { return false }

    return !commands.contains(where: \.isHandoffMenu) && button.role != .staticText &&
      canEditUIElements(in: commands)
  }

  static func canEditUIElements(in commands: [ConfigurationDocument.CommandRow]) -> Bool {
    if isPinnedUIChain(commands) || hasFileMenuMatch(commands) { return true }
    if commands.count > 2, Set(commands.map(\.id)).count == commands.count,
       commands.contains(where: { $0.editableUIElementButton != nil }),
       commands.count(where: \.isEffectivelyEnabled) == 1,
       commands.first(where: \.isEffectivelyEnabled)?.editableMenuBarCommand != nil {
      return commands.allSatisfy {
        $0.editableMenuBarCommand != nil || $0.editableLiteralInlineShell != nil || $0.editableUIElementButton != nil
      }
    }
    if commands.count == 2, let menu = commands.firstIndex(where: \.isHandoffMenu) {
      guard commands[0].id != commands[1].id, let button = commands[1 - menu].editableUIElementButton else {
        return false
      }

      if commands[0].isEffectivelyEnabled != commands[1].isEffectivelyEnabled { return button.role != .staticText }

      return menu == 0 && commands[0].supportsHandoff(button.role, button.property)
    }
    return !commands.isEmpty && Set(commands.map(\.id)).count == commands.count && commands.allSatisfy {
      guard let command = $0.editableUIElementButton else { return false }

      return commands.count == 1 || command.role != .staticText
    }
  }

  fileprivate static func hasFileMenuMatch(_ rows: [ConfigurationDocument.CommandRow]) -> Bool {
    rows.count == 3 && Set(rows.map(\.id)).count == 3 && rows[0].editableAppleScriptPath != nil &&
      rows[1].editableMenuBarCommand != nil && rows[2].editableUIElementButton != nil
  }

  mutating func setUIElementButton(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, role: Command.UIElement.Role = .button,
    property: Command.UIElement.Property, value: String,
  ) throws {
    guard (role == .staticText) == (property == .value), Command.UIElement.isValidMatchValue(value) else {
      throw ConfigurationWriter.SaveError.invalidUIElementMatch
    }

    let workflow = try workflow(at: address)
    let key = try workflow.validateKeyElement(role, property)
    let pinned = workflow.hasPinnedUIChain
    let handoff = !pinned && workflow.commands.first?.isHandoffMenu == true &&
      (commandID == nil || workflow.commands.allSatisfy(\.isEffectivelyEnabled))
    guard !handoff || workflow.commands[0].supportsHandoff(role, property)
    else { throw ConfigurationWriter.SaveError.invalidUIElementMatch }

    if let commandID {
      guard Self.canEditUIElements(in: workflow.commands),
            workflow.commands.count == 1 || pinned || role != .staticText,
            let index = Self.uniqueIndex(commandID, in: workflow.commands),
            let previous = workflow.commands[index].editableUIElementButton, !handoff || previous.role == role
      else { throw ConfigurationWriter.SaveError.unsupportedUIElementButton }
      guard !pinned || (previous.role == role && previous.property == property)
      else { throw ConfigurationWriter.SaveError.invalidUIElementMatch }
      guard previous.role != role || previous.property != property ||
        !previous.value.utf8.elementsEqual(value.utf8) else { return }

      let row = workflow.commands[index]
      var command = Command.UIElement(role: role, property: property, value: value, meta: previous.meta)
      command.predicateID = previous.predicateID
      try editWorkflow(at: address) {
        $0.commands[index] = .init(
          id: row.id,
          name: row.name,
          isEnabled: row.isEnabled,
          kind: row.kind,
          content: .uiElement(command),
        )
      }
    } else {
      guard Self.canAppendUIElement(to: workflow.commands), workflow.commands.isEmpty || role != .staticText
      else { throw ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow }

      let name = role == .button ? "UI Element Button" : "UI Element"
      var command = Command.UIElement(role: role, property: property, value: value, meta: .init(name: name))
      command.predicateID = UUID().uuidString
      try editWorkflow(at: address) {
        $0.commands.append(.init(
          id: command.meta.id, name: name, isEnabled: true, kind: "uiElementCommand", content: .uiElement(command),
        ))
        if handoff { $0.execution = role == .radioButton ? "concurrent" : "serial" }
        if key { $0.execution = "serial" }
      }
    }
    requiresActivationReview = true
  }
}

extension ConfigurationDocument.Workflow {
  fileprivate func validateKeyElement(
    _ role: Command.UIElement.Role, _ property: Command.UIElement.Property,
  ) throws -> Bool {
    guard ConfigurationFile.canAppendKeyElement(to: commands) || ConfigurationFile.isKeyElementChain(commands)
    else { return false }
    guard role == .wildcard, property == .identifier else { throw ConfigurationWriter.SaveError.invalidUIElementMatch }
    guard hasManualUIContext, execution == nil || execution == "serial"
    else { throw ConfigurationWriter.SaveError.unsupportedUIElementButton }

    return true
  }

  var importedMenuScriptButtons: [ConfigurationDocument.CommandRow]? {
    guard isEnabled, execution == "serial", !hasExplicitActivation, commands.count == 4,
          Set(commands.map(\.id)).count == 4, commands[0].isEnabled == false, commands[0].isHandoffMenu,
          commands[1].isEnabled == false, let button = commands[1].migratedButton(),
          let match = button.editableUIElementButton, match.role == .button, match.property == .description,
          commands[2].isEffectivelyEnabled, commands[2].isHandoffMenu,
          commands[3].isEffectivelyEnabled, commands[3].pinnedShell?.shellExecution == .shell,
          executionSupport.literalInlineShellCommandIDsRequiringApproval == [commands[3].id] else { return nil }

    var rows = commands
    rows[1] = button
    return rows
  }

  // Preserve the exact predicate in the draft, not permission to continue after the match.
  mutating func migrateWithheldMatch(projected: Self? = nil) -> Bool {
    guard execution == "serial", hasManualUIContext, (2 ... 4).contains(commands.count),
          Set(commands.map(\.id)).count == commands.count else { return false }

    let index = commands.count == 2 ? 0 : 1
    guard let button = (projected ?? self).commands[index].migratedButton(),
          let match = button.editableUIElementButton,
          commands.prefix(3).allSatisfy(\.isEffectivelyEnabled) else { return false }

    switch commands.count {
    case 2:
      guard match.role == .staticText, match.property == .value,
            commands[1].editableUserMode?.action == .disable else { return false }

    case 3:
      guard !isEnabled, case let .application(app) = commands[0].content, app.action == .open,
            match.role == .button, match.property == .description,
            case .activateLastApplication = commands[2].content else { return false }

    default:
      guard hasDisabledPointHandoff, commands[3].isEnabled == false else { return false }
    }
    commands[index] = button
    return true
  }

  var migratedUIElements: [ConfigurationDocument.CommandRow]? {
    if commands.count == 1, execution == "concurrent", let row = commands.first?.migratedButtonPredicate {
      return [row]
    }
    if commands.count == 2, let menuIndex = commands.firstIndex(where: { $0.editableMenuBarCommand != nil }) {
      return migratedMenuPair(menuIndex: menuIndex)
    }
    if commands.first?.kind != "uiElementCommand" {
      guard (2 ... 7).contains(commands.count), allowsPinnedInput,
            commands.contains(where: { $0.kind == "uiElementCommand" && $0.legacyPayload != nil }) else { return nil }

      let rows = commands.compactMap { row in
        row.kind == "uiElementCommand" ? row.migratedButton() : row.migratedNativeCommand(rows: commands) ?? row
      }
      guard rows.count == commands.count else { return nil }

      if ConfigurationFile.hasFileMenuMatch(rows) {
        guard execution == "concurrent", rows[0].isEnabled == false, rows[1].isEnabled == false,
              rows[0].keyboardScriptDigest == nil, rows[1].isHandoffMenu, rows[2].isEffectivelyEnabled,
              let button = originalButton, button.role == .wildcard, button.property == .description,
              importedKeyboardRoute == nil else { return nil }

        return rows
      }
      guard ConfigurationFile.isPinnedUIChain(rows),
            ConfigurationFile.isMenuSelectionChain(rows) || rows.allSatisfy(\.isEffectivelyEnabled) else { return nil }

      return allowsPinnedChain(rows) ? rows : nil
    }

    let converted = commands.compactMap { $0.migratedButton() }
    guard converted.count == commands.count, ConfigurationFile.canEditUIElements(in: converted) else { return nil }

    if ConfigurationFile.isPinnedTextChain(converted) {
      guard allowsPinnedInput, converted.allSatisfy(\.isEffectivelyEnabled) else { return nil }
    }

    return converted
  }

  private func migratedMenuPair(menuIndex: Int) -> [ConfigurationDocument.CommandRow]? {
    let buttonIndex = 1 - menuIndex
    guard let button = commands[buttonIndex].migratedButton(allowDisabledRow: true),
          let role = button.editableUIElementButton?.role
    else { return nil }

    var rows = commands
    rows[menuIndex] = commands[menuIndex].migratedNativeCommand() ?? commands[menuIndex]
    rows[buttonIndex] = button
    guard ConfigurationFile.canEditUIElements(in: rows) else { return nil }

    // A disabled sibling is not a sheet handoff. Preserve only the existing single action.
    if commands[0].isEffectivelyEnabled != commands[1].isEffectivelyEnabled {
      guard commands[menuIndex].isEffectivelyEnabled ? savedMenuBar != nil : originalButton != nil
      else { return nil }
    } else if originalMenuButton(radio: role == .radioButton, tab: role == .wildcard) == nil {
      return nil
    }
    return rows
  }
}

public extension ConfigurationDocument.CommandRow {
  fileprivate var isHandoffMenu: Bool {
    guard legacyPayload == nil, !hasConflictingIdentity, let menu = editableMenuBarCommand else { return false }

    return menu.application == nil && menu.meta.notification == nil && menu.meta.variableName == nil &&
      (0 ... 500).contains(menu.meta.delay ?? 0)
  }

  fileprivate func supportsHandoff(_ role: Command.UIElement.Role, _ property: Command.UIElement.Property) -> Bool {
    guard let menu = editableMenuBarCommand else { return false }

    if menu.meta.delay != nil { return role == .button && property == .description }
    if role == .wildcard { return property == .title && menu.namedPath?.count == 3 }

    return role == .radioButton && property == .description
  }

  internal func migratedButton(allowDisabledRow: Bool = false) -> Self? {
    guard kind == "uiElementCommand", !hasConflictingIdentity, migrationReview == nil,
          inlineShellRevision == nil, keyboardScriptDigest == nil,
          let legacyPayload, case var .uiElement(current) = content, current.predicateID == nil,
          !id.isEmpty, current.meta.isEnabled == (isEnabled ?? true) || (allowDisabledRow && isEnabled == false)
    else { return nil }

    let data = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let saved = try? V3UIElementCommand.exactMatch(data), saved.value.utf8.elementsEqual(current.value.utf8)
    else { return nil }

    current.predicateID = saved.predicateID
    guard current == saved else { return nil }

    return .init(id: id, name: name, isEnabled: isEnabled, kind: kind, content: .uiElement(current))
  }

  var editableUIElementButton: Command.UIElement? {
    guard !id.isEmpty, kind == nil || kind == "uiElementCommand", legacyPayload == nil,
          case let .uiElement(command) = content, command.isValid, command.searchScope == nil,
          command.preferredSidebarRow == nil, !hasConflictingIdentity
    else { return nil }

    return command
  }
}
