import ApplicationCatalog
import Commands
import Configuration
import FileSystem
import Foundation
import KeyCodeSystem

extension EditorConfiguration {
  struct RenameDraft: Identifiable {
    let address: ConfigurationWriter.WorkflowAddress
    let snapshot: ConfigurationDocument
    let name: String

    var id: ConfigurationWriter.WorkflowAddress { address }
  }

  var canEditKeyboardShortcut: Bool {
    guard let draft = renameDraft(), let file = draft.snapshot.file else { return false }

    return (try? file.checkKeyboardShortcutEligibility(at: draft.address)) != nil
  }

  var canClearKeyboardShortcut: Bool {
    guard let draft = renameDraft() else { return false }

    return draft.snapshot.file?.canClearKeyboardShortcut(at: draft.address) == true
  }

  var canEditKeyboardSequence: Bool {
    guard let draft = renameDraft(), let file = draft.snapshot.file else { return false }

    return (try? file.checkKeyboardSequenceEligibility(at: draft.address)) != nil
  }

  var canClearKeyboardSequence: Bool {
    guard let draft = renameDraft() else { return false }

    return draft.snapshot.file?.canClearKeyboardSequence(at: draft.address) == true
  }

  func saveRename(_ draft: RenameDraft, name: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.editWorkflow(at: draft.address) { $0.name = name }
    }
  }

  func duplicateWorkflow(_ draft: RenameDraft) async throws {
    let id = UUID().uuidString
    try await saveWorkflow(draft) { file in
      try file.duplicateWorkflow(at: draft.address, withID: id)
    }
    selectWorkflow(id)
  }

  func saveWorkflowEnabled(_ draft: RenameDraft, isEnabled: Bool) async throws {
    try await saveWorkflow(draft) { file in
      try file.setWorkflowEnabled(isEnabled, at: draft.address)
    }
  }

  func removeWorkflow(_ draft: RenameDraft) async throws {
    try await saveWorkflow(draft) { file in
      try file.removeWorkflow(at: draft.address)
    }
  }

  func duplicateCommand(_ draft: RenameDraft, commandID: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.duplicateCommand(commandID, at: draft.address)
    }
  }

  func removeCommand(_ draft: RenameDraft, commandID: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.removeCommand(commandID, at: draft.address)
    }
  }

  func saveCommandEnabled(_ draft: RenameDraft, commandID: String, isEnabled: Bool) async throws {
    try await saveWorkflow(draft) { file in
      try file.setCommandEnabled(isEnabled, commandID: commandID, at: draft.address)
    }
  }

  func moveCommand(
    _ draft: RenameDraft,
    commandID: String,
    direction: ConfigurationFile.CommandMoveDirection,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.moveCommand(commandID, direction: direction, at: draft.address)
    }
  }

  func moveCommand(_ draft: RenameDraft, commandID: String, toOffset offset: Int) async throws {
    try await saveWorkflow(draft) { file in
      try file.moveCommand(commandID, toOffset: offset, at: draft.address)
    }
  }

  func clearKeyboardShortcut(_ draft: RenameDraft) async throws {
    try await saveWorkflow(draft) { file in
      try file.clearKeyboardShortcut(at: draft.address)
    }
  }

  func saveWindowFocus(_ draft: RenameDraft, commandID: String?, kind: Command.WindowFocus.Kind) async throws {
    try await saveWorkflow(draft) { file in
      try file.setWindowFocus(at: draft.address, commandID: commandID, kind: kind)
    }
  }

  func saveWindowTiling(_ draft: RenameDraft, commandID: String?, kind: Command.WindowTiling.Kind) async throws {
    try await saveWorkflow(draft) { file in
      try file.setWindowTiling(at: draft.address, commandID: commandID, kind: kind)
    }
  }

  func saveWindowTidy(_ draft: RenameDraft, commandID: String?, rules: [Command.WindowTidy.Rule]) async throws {
    try await saveWorkflow(draft) { file in
      try file.setWindowTidy(at: draft.address, commandID: commandID, rules: rules)
    }
  }

  func saveCommandText(
    _ draft: RenameDraft, commandID: String?, input: String,
    mode: Command.Text.Insertion.Mode? = nil, actions: Set<Command.Text.Insertion.Action>? = nil,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setCommandText(at: draft.address, commandID: commandID, input: input, mode: mode, actions: actions)
    }
  }

  func saveInputSource(_ draft: RenameDraft, commandID: String?, inputSourceID: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.setInputSource(at: draft.address, commandID: commandID, inputSourceID: inputSourceID)
    }
  }

  func saveOpenCommand(
    _ draft: RenameDraft, commandID: String?, path: String, application: ApplicationCatalog.Application?,
    reuseBrowserTab: Bool? = nil,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setOpenCommand(
        at: draft.address, commandID: commandID, path: path, application: application, reuseBrowserTab: reuseBrowserTab,
      )
    }
  }

  func saveApplicationCommand(
    _ draft: RenameDraft, commandID: String?, action: Command.Application.Action,
    application: ApplicationCatalog.Application,
    modifiers: Set<Command.Application.Modifier>,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setApplicationCommand(
        at: draft.address, commandID: commandID, action: action, application: application, modifiers: modifiers,
      )
    }
  }

  func saveKeyboardPeek(
    _ draft: RenameDraft, commandID: String?, application: ApplicationCatalog.Application,
    modifiers: Set<Command.Application.Modifier>,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setKeyboardPeek(at: draft.address, commandID: commandID, application: application, modifiers: modifiers)
    }
  }

  func saveSystemCommand(
    _ draft: RenameDraft, commandID: String?, command: ConfigurationFile.SystemCommand,
  ) async throws {
    try await saveWorkflow(draft) { file in
      if let commandID {
        guard case let .navigation(action) = command else { throw ConfigurationWriter.SaveError.unsupportedSource }

        try file.setNavigation(action, at: draft.address, commandID: commandID)
      } else {
        try file.appendSystemCommand(command, at: draft.address)
      }
    }
  }

  func addNotification(_ draft: RenameDraft, action: ConfigurationFile.NotificationAction) async throws {
    try await saveWorkflow(draft) { file in
      try file.appendNotification(at: draft.address, action: action)
    }
  }

  func saveShell(_ draft: RenameDraft, commandID: String?, source: String, executable: Bool) async throws {
    try await saveWorkflow(draft) { file in
      if let commandID {
        try file.setLiteralInlineShellSource(source, commandID: commandID, at: draft.address)
      } else {
        try file.appendShell(source, executable: executable, at: draft.address)
      }
    }
  }

  func saveInlineAppleScript(_ draft: RenameDraft, commandID: String?, source: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.setInlineAppleScript(at: draft.address, commandID: commandID, source: source)
    }
  }

  func saveAppleScriptPath(_ draft: RenameDraft, commandID: String?, path: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.setAppleScriptFile(at: draft.address, commandID: commandID, path: path)
    }
  }

  func saveInlineJXA(_ draft: RenameDraft, commandID: String?, source: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.setInlineJXA(at: draft.address, commandID: commandID, source: source)
    }
  }

  func saveMenuBar(
    _ draft: RenameDraft, commandID: String?, tokens: [Command.MenuBar.Token],
    application: ApplicationCatalog.Application?,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setMenuBar(at: draft.address, commandID: commandID, tokens: tokens, application: application)
    }
  }

  func addActivateLastApplication(_ draft: RenameDraft) async throws {
    try await saveWorkflow(draft) { file in
      try file.appendActivateLastApplication(at: draft.address)
    }
  }

  func saveMouseClick(_ draft: RenameDraft, commandID: String?, kind: Command.Mouse.Kind) async throws {
    try await saveWorkflow(draft) { file in
      try file.setMouseClick(at: draft.address, commandID: commandID, kind: kind)
    }
  }

  func saveUIElementButton(
    _ draft: RenameDraft, commandID: String?, role: Command.UIElement.Role,
    property: Command.UIElement.Property, value: String,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setUIElementButton(at: draft.address, commandID: commandID, role: role, property: property, value: value)
    }
  }

  func addMenuButtons(_ draft: RenameDraft, first: String, second: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.appendMenuButtons(at: draft.address, first: first, second: second)
    }
  }

  func addMouseText(_ draft: RenameDraft, values: [String]) async throws {
    try await saveWorkflow(draft) { file in
      try file.appendMouseText(at: draft.address, values: values)
    }
  }

  func saveButtonPredicate(
    _ draft: RenameDraft, commandID: String?, predicate: Command.UIElement.ButtonPredicate,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setButtonPredicate(at: draft.address, commandID: commandID, predicate: predicate)
    }
  }

  func saveWorkflowCall(_ draft: RenameDraft, commandID: String?, workflowID: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.setWorkflowCall(at: draft.address, commandID: commandID, workflowID: workflowID)
    }
  }

  func addRepeatLastWorkflow(_ draft: RenameDraft) async throws {
    try await saveWorkflow(draft) { file in
      try file.appendRepeatLastWorkflow(at: draft.address)
    }
  }

  func saveSentKeystrokes(_ draft: RenameDraft, commandID: String?, keys: [Command.KeyboardSequence.Key]) async throws {
    try await saveWorkflow(draft) { file in
      try file.setSentKeystrokes(at: draft.address, commandID: commandID, keys: keys)
    }
  }

  func saveLayoutPlayback(
    _ draft: RenameDraft, commandID: String?, playback: Command.KeyboardSequence.LayoutPlayback,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setLayoutPlayback(at: draft.address, commandID: commandID, playback: playback)
    }
  }

  func saveRunShortcut(
    _ draft: RenameDraft, commandID: String?, shortcutIdentifier: String, variableName: String,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setRunShortcut(
        at: draft.address, commandID: commandID, shortcutIdentifier: shortcutIdentifier, variableName: variableName,
      )
    }
  }

  func saveUserMode(
    _ draft: RenameDraft, commandID: String?, action: ConfigurationDocument.CommandRow.UserModeAction, modeID: String,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setUserMode(at: draft.address, commandID: commandID, action: action, modeID: modeID)
    }
  }

  func saveKeyboardPanel(
    _ draft: RenameDraft, commandID: String?, action: ConfigurationDocument.CommandRow.KeyboardPanelAction,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setKeyboardPanel(at: draft.address, commandID: commandID, action: action)
    }
  }

  func saveKeyboardShortcut(
    _ draft: RenameDraft, keyCode: UInt16, modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setKeyboardShortcut(at: draft.address, keyCode: keyCode, modifiers: modifiers)
    }
  }

  func saveKeyboardSequence(
    _ draft: RenameDraft, sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setKeyboardSequence(at: draft.address, sequence: sequence)
    }
  }

  func clearKeyboardSequence(_ draft: RenameDraft) async throws {
    try await saveWorkflow(draft) { file in
      try file.clearKeyboardSequence(at: draft.address)
    }
  }

  func keyboardSequenceIssue(
    _ draft: RenameDraft,
    sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
  ) -> String? {
    guard matches(draft), var file = draft.snapshot.file else {
      return ConfigurationWriter.SaveError.conflict.localizedDescription
    }

    do {
      try file.setKeyboardSequence(at: draft.address, sequence: sequence)
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  func keyboardShortcutIssue(
    _ draft: RenameDraft, keyCode: UInt16, modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
    layout: KeyCodeSystem.Layout? = nil,
  ) -> String? {
    guard matches(draft), let file = draft.snapshot.file else {
      return ConfigurationWriter.SaveError.conflict.localizedDescription
    }

    do {
      let ids = try file.keyboardShortcutConflicts(at: draft.address, keyCode: keyCode, modifiers: modifiers)
      guard !ids.isEmpty else { return nil }

      var owners: [String] = []
      for configuration in file.configurations {
        for group in configuration.groups where group.isEnabled {
          for workflow in group.workflows where workflow.isEnabled && ids.contains(workflow.id) {
            let shortcut = EditorShortcutBadge.conflictLabel(workflow, layout: layout)
            owners.append("\(shortcut) — \(configuration.name) › \(group.name) › \(workflow.name)")
          }
        }
      }
      guard !owners.isEmpty else { return ConfigurationWriter.SaveError.keyboardShortcutConflict.localizedDescription }

      return "Conflicts with:\n" + owners.joined(separator: "\n")
    } catch {
      return error.localizedDescription
    }
  }

  private func saveWorkflow(
    _ draft: RenameDraft, update: @Sendable (inout ConfigurationFile) throws -> Void,
  ) async throws {
    try await saveRevision(draft.snapshot, while: { matches(draft) }, update: update)
  }
}
