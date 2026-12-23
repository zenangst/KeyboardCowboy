import Commands
import Foundation

extension ConfigurationDocument.Workflow {
  func executionStep(
    _ row: ConfigurationDocument.CommandRow, variables: Set<String>, allowsPeek: Bool, allowsLiteralInlineShell: Bool,
    legacyUserModeOwner: (id: String, modeIDs: Set<String>)?,
  ) -> ExecutionStep? {
    switch row.content {
    case .shortcut:
      guard let command = row.editableRunShortcut, !row.hasConflictingIdentity,
            UUID(uuidString: command.shortcutIdentifier) != nil else { return nil }

      return .shortcut(command)
    case let .open(command):
      guard row.preservesSavedNotification(command.meta, kind: "openCommand"),
            command.supportsSavedDestination(variables: variables),
            command.application.map({ Command.Open.isBundleIdentifier($0.bundleIdentifier) }) ?? true
      else { return nil }

      return .open(command)
    case let .application(command):
      guard command.supportsManualExecution || (allowsPeek && command.action == .peek) else { return nil }

      return .application(command)
    case let .script(command):
      return scriptStep(command, row: row, variables: variables, allowsLiteralInlineShell: allowsLiteralInlineShell)
    case let .userMode(action, modeID, metadata) where row.editableUserMode != nil,
         let .legacyUserMode(action, modeID, metadata):
      guard let owner = legacyUserModeOwner, owner.modeIDs.contains(modeID), metadata.supportsSavedStatusOutput else {
        return nil
      }

      return .legacyUserMode(action, configurationID: owner.id, modeID: modeID, metadata: metadata)
    default: return Self.windowStep(row)
    }
  }

  private func scriptStep(
    _ command: Command.Script, row: ConfigurationDocument.CommandRow, variables: Set<String>,
    allowsLiteralInlineShell: Bool,
  ) -> ExecutionStep? {
    guard row.preservesSavedNotification(command.meta, kind: "scriptCommand") else { return nil }

    if command.isSupportedInlineAppleScript { return .appleScript(command) }
    guard allowsLiteralInlineShell, !id.isEmpty, ConfigurationFile.uniqueIndex(row.id, in: commands) != nil
    else { return nil }

    if row.editableInlineJXA != nil { return .inlineJXA(command) }
    if commands.count == 1 || row.legacyPayload == nil, row.reviewedAppleScriptFile != nil {
      return .appleScript(command)
    }
    guard row.inlineShellRevision != nil, let shell = row.editableLiteralInlineShell,
          !variables.contains(where: { shell.source.contains("$" + $0) })
    else { return nil }

    return .literalInlineShell(command, workflowID: id, commandID: row.id)
  }

  private static func windowStep(_ row: ConfigurationDocument.CommandRow) -> ExecutionStep? {
    switch row.content {
    case let .windowFocus(command):
      guard command.kind.isSupportedManually else { return nil }

      return .windowFocus(command.kind, metadata: command.meta)
    case let .windowTiling(command):
      return .windowTiling(command)
    case let .windowManagement(command):
      guard command.kind.isValid, row.legacyPayload == nil || row.archivedWindowManagement != nil else { return nil }

      return .windowManagement(command)
    case let .windowTidy(command):
      guard command.rules.allSatisfy(\.isValid) else { return nil }

      return .windowTidy(command)
    case let .windowSystem(command):
      return .windowSystem(command)
    default: return systemStep(row.content)
    }
  }

  private static func systemStep(_ content: ConfigurationDocument.CommandRow.Content) -> ExecutionStep? {
    switch content {
    case let .dock(action, metadata):
      guard metadata.supportsSavedStatusOutput else { return nil }

      return .dock(action, metadata: metadata)
    case let .showNotificationCenter(metadata):
      guard metadata.supportsSavedStatusOutput else { return nil }

      return .showNotificationCenter(metadata)
    case let .navigation(action, metadata):
      guard action.isValid, metadata.supportsSavedStatusOutput else { return nil }

      return .navigation(action, metadata: metadata)
    case let .dismissNotification(metadata):
      return .dismissNotification(metadata)
    case let .openNotification(metadata):
      return .openNotification(metadata)
    case let .openNotificationDetails(metadata):
      return .openNotificationDetails(metadata)
    default: return inputStep(content)
    }
  }

  private static func inputStep(_ content: ConfigurationDocument.CommandRow.Content) -> ExecutionStep? {
    switch content {
    case let .inputSource(command):
      guard command.isValid else { return nil }

      return .inputSource(command)
    case let .keyboardSequence(command):
      guard command.isValid else { return nil }

      return .keyboardSequence(command)
    default: return interactionStep(content)
    }
  }

  private static func interactionStep(_ content: ConfigurationDocument.CommandRow.Content) -> ExecutionStep? {
    switch content {
    case let .mouse(command):
      return .mouseClick(command)
    case let .menuBar(command):
      guard command.isSupportedSavedMenuPath else { return nil }

      return .menuBar(command)
    case let .activateLastApplication(metadata):
      return .activateLastApplication(metadata)
    case let .uiElement(command):
      guard command.isValid else { return nil }

      return .uiElement(command)
    default: return nil
    }
  }
}
