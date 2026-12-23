import Commands
import Configuration
import SwiftUI

extension DetailSplit.CommandsSection {
  @Injectable
  struct NewCommandMenu: View {
    let editing: Editing
    let notify: (ConfigurationFile.NotificationAction) -> Void

    var content: some View {
      Menu {
        if ConfigurationFile.canAppendMenuButtons(to: editing.commands) {
          Button("Pinned Menu Buttons (Manual)") { editing.editMenuButtons() }
          Button("Pinned Menu Selection (Manual)") { editing.editFinalKey(selection: true) }
        }
        if ConfigurationFile.canAppendMouseText(to: editing.commands) {
          Button("Static Text (Manual)") { editing.editMouseText() }
        }
        if ConfigurationFile.canAppendFinalKey(to: editing.commands) {
          Button("Pinned Final Key (Manual)") { editing.editFinalKey() }
        }
        if ConfigurationFile.canAppendKeyElement(to: editing.commands) {
          Button("UI Element by Identifier (Manual)") { editing.editUIElementButton() }
          standardCommands
        } else if editing.commands.count == 1, editing.commands.first?.editableMenuBarCommand != nil,
                  ConfigurationFile.canAppendUIElement(to: editing.commands) {
          Button("UI Element (Keyboard Handoff)") { editing.editUIElementButton() }
          standardCommands
        } else if !editing.commands.isEmpty, ConfigurationFile.canAppendUIElement(to: editing.commands) {
          Button("UI Element") { editing.editUIElementButton() }
        } else {
          standardCommands
        }
      } label: {
        Label("New Command", systemImage: "plus")
      }
    }

    @ViewBuilder private var standardCommands: some View {
      Menu("Applications") {
        Button("Activate Last Application") { editing.newActivateLastApplication() }
        Button("Close App") { editing.editApplication(.close) }
        Button("Hide App") { editing.editApplication(.hide) }
        Button("Open App") { editing.editApplication(.open) }
        Button("Peek App") { editing.editApplication(.peek) }
        Button("Unhide App") { editing.editApplication(.unhide) }
      }
      Menu("Keyboard") {
        Button("Change Input Source") { editing.editInputSource() }
        Button("Send Keystrokes") { editing.editSentKeystrokes() }
        Menu("Keyboard Panel") {
          ForEach(ConfigurationDocument.CommandRow.KeyboardPanelAction.allCases, id: \.self) { action in
            Button(action.label) { editing.editKeyboardPanel(action) }
          }
        }
        .disabled(!editing.commands.isEmpty)
      }
      Menu("Mouse") {
        Button("Mouse Click") { editing.editMouseClick() }
      }
      Menu("Open File/Folder") {
        Button("Open File, Folder, or URL") { editing.editOpen() }
      }
      Menu("Scripting") {
        Button("Inline AppleScript") { editing.editInlineAppleScript() }
        Button("Compiled AppleScript File") { editing.editAppleScriptPath() }
        Button("Inline JavaScript for Automation (JXA)") { editing.editInlineJXA() }
        Button("Inline Shell Script") { editing.editShell() }
        Button("Executable File") { editing.editShell(kind: .executable) }
      }
      Menu("Shortcuts") {
        Button("Run Shortcut") { editing.editRunShortcut() }
      }
      Menu("Spaces") {
        Button("Back to Previous Space") { editing.newSystem(.navigation(.backSpace)) }
        Button("Last Focused Window") { editing.newSystem(.navigation(.lastFocusedWindow(acrossSpaces: false))) }
        Button("Move Window to Desktop") { editing.newSystem(.navigation(.moveWindowToDesktop(1))) }
        Button("Next Space") { editing.newSystem(.navigation(.nextSpace(wrap: false))) }
        Button("Open App in Space") { editing.newSystem(.navigation(.openAppInSpace(bundleID: ""))) }
        Button("Previous Space") { editing.newSystem(.navigation(.previousSpace(wrap: false))) }
        Button("Switch to Desktop") { editing.newSystem(.navigation(.desktop(1))) }
      }
      Menu("System") {
        Button("Application Windows") { editing.newSystem(.dock(.applicationWindows)) }
        Button("Dismiss Notification…") { notify(.dismiss) }
        Button("Mission Control") { editing.newSystem(.dock(.missionControl)) }
        Button("Open Notification…") { notify(.open) }
        Button("Open Notification Details…") { notify(.details) }
        Button("Show Desktop") { editing.newSystem(.dock(.showDesktop)) }
        Button("Show Notification Center") { editing.newSystem(.showNotificationCenter) }
        Button("User Mode") { editing.editUserMode() }
          .disabled(editing.configuration.renameDraft().flatMap { revision in
            revision.snapshot.file?.userModeOptions(configurationID: revision.address.configurationID).isEmpty
          } ?? true)
      }
      Menu("Text") {
        Button("Insert Text") { editing.editText() }
      }
      Menu("UI Automation") {
        Button("Menu Bar") { editing.editMenuBar() }
        if editing.commands.isEmpty {
          Button("UI Element") { editing.editUIElementButton() }
          Button("UI Element Predicate") { editing.editButtonPredicate() }
        }
      }
      Menu("Window") {
        ForEach(Command.WindowSystem.Kind.allCases, id: \.self) { action in
          Button(action.actionLabel) { editing.editWindowSystem(action) }
        }
        Button("Next Window") { editing.edit(.moveFocusToNextWindowGlobal) }
        Button("Previous Window") { editing.edit(.moveFocusToPreviousWindowGlobal) }
        Button("Tidy Windows") { editing.editWindowTidy() }
        Button("Window Management") { editing.editWindowManagement(.center) }
        Button("Window Tiling") { editing.editTiling(.left) }
      }
      Menu("Workflow") {
        Button("Repeat Last Workflow") { editing.newRepeatLastWorkflow() }
        Button("Run Workflow") { editing.editWorkflowCall() }
      }
    }
  }
}

extension DetailSplit.CommandsSection.Draft.Kind {
  static func element(in rows: [ConfigurationDocument.CommandRow], adding: Bool) -> Self {
    let pinned = ConfigurationFile.isPinnedUIChain(rows) || ConfigurationFile.canAppendKeyElement(to: rows)
    return .uiElementButton(
      standalone: rows.count == (adding ? 0 : 1),
      handoff: !pinned && rows.first?.editableMenuBarCommand != nil &&
        (adding || rows.allSatisfy(\.isEffectivelyEnabled)),
      manualChain: pinned,
    )
  }
}

extension DetailSplit.CommandsSection.Draft {
  func reviewedChain(_ rows: [ConfigurationDocument.CommandRow]) throws -> Kind {
    let allowed = switch kind {
    case .mouseText: ConfigurationFile.canAppendMouseText(to: rows)
    case .menuButtons, .menuSelection: ConfigurationFile.canAppendMenuButtons(to: rows)
    case let .finalKey(menu):
      ConfigurationFile.canAppendFinalKey(to: rows) && menu == (rows.first?.editableMenuBarCommand != nil)
    default: false
    }
    guard commandID == nil, allowed else { throw ConfigurationWriter.SaveError.unsupportedSource }

    return kind
  }
}

extension DetailSplit.CommandsSection.Editing {
  func editFinalKey(selection: Bool = false) {
    guard let revision = configuration.renameDraft(),
          ConfigurationFile.canAppendFinalKey(to: commands)
    else { return }

    values.input = ""
    values.finalKeyText = ""
    values.firstMenuButtonTitle = ""
    values.popupIdentifier = ""
    values.layoutPlaybackKeys = [.init()]
    error = nil
    draft = .init(
      revision: revision, commandID: nil,
      kind: selection ? .menuSelection : .finalKey(menu: commands.first?.editableMenuBarCommand != nil),
    )
  }
}

extension DetailSplit.CommandsSection.Values {
  private var finalKey: Command.KeyboardSequence.LayoutPlayback.Key? {
    guard layoutPlaybackKeys.count == 1 else { return nil }

    return LayoutPlaybackFields.validPlayback(keys: layoutPlaybackKeys, iterations: 1)?.keys.first
  }

  func validChain(_ kind: DetailSplit.CommandsSection.Draft.Kind) -> Bool {
    switch kind {
    case .menuSelection:
      finalKey != nil && [firstMenuButtonTitle, popupIdentifier, input].allSatisfy(Command.UIElement.isValidMatchValue)
    case .mouseText:
      Command.UIElement.isValidMatchValue(input) &&
        (secondMouseTextValue.isEmpty || Command.UIElement.isValidMatchValue(secondMouseTextValue))
    case .menuButtons:
      Command.UIElement.isValidMatchValue(firstMenuButtonTitle) &&
        Command.UIElement.isValidMatchValue(secondMenuButtonTitle)
    case let .finalKey(menu):
      finalKey != nil && Command.UIElement.isValidMatchValue(input) &&
        (!menu || Command.UIElement.isValidMatchValue(finalKeyText))
    default: false
    }
  }

  func saveChain(_ draft: DetailSplit.CommandsSection.Draft, configuration: EditorConfiguration) async throws {
    switch draft.kind {
    case .menuSelection:
      guard let finalKey else { throw ConfigurationWriter.SaveError.invalidSentKeystrokes }

      try await configuration.addMenuSelection(
        draft.revision, button: firstMenuButtonTitle, popup: popupIdentifier, title: input, key: finalKey,
      )
    case let .finalKey(menu):
      guard let finalKey else { throw ConfigurationWriter.SaveError.invalidSentKeystrokes }

      try await configuration.addFinalKey(
        draft.revision, text: menu ? finalKeyText : nil, description: input, key: finalKey,
      )
    case .menuButtons:
      try await configuration.addMenuButtons(draft.revision, first: firstMenuButtonTitle, second: secondMenuButtonTitle)
    case .mouseText:
      let values = secondMouseTextValue.isEmpty ? [input] : [input, secondMouseTextValue]
      try await configuration.addMouseText(draft.revision, values: values)
    default: throw ConfigurationWriter.SaveError.unsupportedSource
    }
  }
}

extension DetailSplit.CommandsSection.Editing {
  func editMouseText() {
    guard let revision = configuration.renameDraft(),
          ConfigurationFile.canAppendMouseText(to: commands)
    else { return }

    values.input = ""
    values.secondMouseTextValue = ""
    error = nil
    draft = DetailSplit.CommandsSection.Draft(revision: revision, commandID: nil, kind: .mouseText)
  }

  func editMenuButtons() {
    guard let revision = configuration.renameDraft(),
          ConfigurationFile.canAppendMenuButtons(to: commands)
    else { return }

    values.firstMenuButtonTitle = ""
    values.secondMenuButtonTitle = ""
    error = nil
    draft = DetailSplit.CommandsSection.Draft(revision: revision, commandID: nil, kind: .menuButtons)
  }
}
