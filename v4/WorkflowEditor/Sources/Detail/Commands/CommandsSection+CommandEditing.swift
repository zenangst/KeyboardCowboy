import ApplicationCatalog
import Bonzai
import Carbon
import Commands
import Configuration
import InputSourceSystem
import SwiftUI

extension DetailSplit.CommandsSection {
  @MainActor struct Editing {
    let configuration: EditorConfiguration
    let commands: [ConfigurationDocument.CommandRow]
    @Binding var values: Values
    @Binding var draft: Draft?
    @Binding var error: String?

    func editAction(_ row: ConfigurationDocument.CommandRow) -> (() -> Void)? {
      switch row.content {
      case .windowFocus:
        guard let command = row.editableWindowFocus else { return nil }

        return { edit(command.kind, commandID: row.id) }
      case .windowTiling:
        guard let command = row.editableWindowTiling else { return nil }

        return { editTiling(command.kind, commandID: row.id) }
      case .windowTidy:
        guard let command = row.editableWindowTidy else { return nil }

        return { editWindowTidy(command.rules, commandID: row.id) }
      case .windowManagement:
        guard let command = row.editableWindowManagement else { return nil }

        return { editWindowManagement(command.kind, commandID: row.id) }
      default: return appEdit(row)
      }
    }

    private func appEdit(_ row: ConfigurationDocument.CommandRow) -> (() -> Void)? {
      switch row.content {
      case .open:
        let command = row.editableOpenCommand ?? configuration.workflowAddress.flatMap { address in
          configuration.document?.file?.editableOpenCommand(at: address, commandID: row.id)
        }
        guard let command else { return nil }

        return { editOpen(command, commandID: row.id) }
      case let .application(command) where command.action == .peek:
        guard let draft = configuration.renameDraft(),
              let peek = draft.snapshot.file?.editableKeyboardPeek(at: draft.address, commandID: row.id)
        else { return nil }

        return { editApplication(.peek, command: peek, commandID: row.id) }
      case .application:
        guard let command = row.editableApplicationCommand else { return nil }

        return { editApplication(command.action, command: command, commandID: row.id) }
      default: return contentEdit(row)
      }
    }

    private func contentEdit(_ row: ConfigurationDocument.CommandRow) -> (() -> Void)? {
      switch row.content {
      case .windowSystem:
        guard let command = row.editableWindowSystem else { return nil }

        return { editWindowSystem(command.kind, commandID: row.id) }
      case let .text(command) where row.kind == nil || row.kind == "textCommand":
        guard case let .insertText(insertion) = command.kind else { return nil }

        return { editText(insertion, commandID: row.id) }
      case let .inputSource(command):
        return { editInputSource(command.inputSourceID, commandID: row.id) }
      case .appFocus:
        guard let command = row.editableAppFocus else { return nil }

        return { editAppFocus(command, commandID: row.id) }
      default: return automationEdit(row)
      }
    }

    private func automationEdit(_ row: ConfigurationDocument.CommandRow) -> (() -> Void)? {
      switch row.content {
      case .script:
        if let shell = row.editableLiteralInlineShell, case .inline = shell.command.source {
          return { editInlineShell(shell.source, commandID: row.id) }
        }
        if let jxa = row.editableInlineJXA {
          return { editInlineJXA(jxa, commandID: row.id) }
        }
        guard let script = row.editableInlineAppleScript else { return nil }

        return { editInlineAppleScript(script.source, commandID: row.id) }
      case let .runWorkflow(command) where row.kind == nil || row.kind == "runWorkflow":
        return { editWorkflowCall(command.workflowID, commandID: row.id) }
      case .keyboardSequence:
        guard let command = row.editableKeyboardSequence else { return nil }

        return { editSentKeystrokes(command, commandID: row.id) }
      case .menuBar:
        guard let command = row.editableMenuBarCommand else { return nil }

        return { editMenuBar(command, commandID: row.id) }
      default: return controlEdit(row)
      }
    }

    private func controlEdit(_ row: ConfigurationDocument.CommandRow) -> (() -> Void)? {
      switch row.content {
      case .mouse:
        guard let command = row.editableMouseClick, case let .click(.focused(anchor)) = command.kind else { return nil }

        return { editMouseClick(anchor, commandID: row.id) }
      case .uiElement where commands.count == 1:
        guard let command = row.editableUIElementButton else { return nil }

        return { editUIElementButton(command, commandID: row.id) }
      case .shortcut:
        guard let command = row.editableRunShortcut else { return nil }

        return { editRunShortcut(command, commandID: row.id) }
      default:
        return nil
      }
    }

    func edit(_ kind: Command.WindowFocus.Kind, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.kind = kind
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .windowFocus)
    }

    func editText(_ insertion: Command.Text.Insertion? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.input = insertion?.input ?? ""
      values.textMode = insertion?.mode ?? .instant
      values.textInsertsReturn = insertion?.actions.contains(.insertEnter) == true
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .text)
    }

    func editTiling(_ kind: Command.WindowTiling.Kind, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.tiling = kind
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .windowTiling)
    }

    func editWindowTidy(_ rules: [Command.WindowTidy.Rule] = [], commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.tidyRules = rules.map { .init(rule: $0) }
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .windowTidy)
    }

    func editWindowManagement(_ kind: Command.WindowManagement.Kind, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.windowManagement = .init(kind)
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .windowManagement)
    }

    func editWindowSystem(_ kind: Command.WindowSystem.Kind, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.windowSystemKind = kind
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .windowSystem)
    }

    func refreshInputSources() {
      values.inputSources = InputSource.Controller().availableInputSources()
    }

    func editInputSource(_ id: String = "", commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.inputSourceID = id
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .inputSource)
    }

    func editOpen(_ command: Command.Open? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.input = command?.path ?? ""
      values.application = command?.application
      values.reuseSafariTab = command?.reuseBrowserTab == true
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .open(savedReuse: values.reuseSafariTab))
    }

    func editAppFocus(_ command: Command.AppFocus, commandID: String) {
      guard let revision = configuration.renameDraft() else { return }

      values.appFocus = .init(command)
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .appFocus)
    }

    func editInlineShell(_ source: String = "", commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.input = source
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .inlineShell)
    }

    func editInlineAppleScript(_ source: String = "", commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.input = source
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .inlineAppleScript)
    }

    func editInlineJXA(_ source: String = "", commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.input = source
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .inlineJXA)
    }

    func editApplication(
      _ action: Command.Application.Action, command: Command.Application? = nil, commandID: String? = nil,
    ) {
      guard let revision = configuration.renameDraft() else { return }

      if action == .peek, commandID == nil {
        do {
          try revision.snapshot.file?.checkKeyboardPeekEligibility(at: revision.address)
        } catch {
          self.error = error.localizedDescription
          return
        }
      }
      values.application = command?.application
      values.openAppModifiers = command?.modifiers ?? []
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .application(action))
    }

    func newActivateLastApplication() {
      guard let revision = configuration.renameDraft() else { return }

      error = nil
      draft = Draft(revision: revision, commandID: nil, kind: .activateLastApplication)
    }

    func editWorkflowCall(_ savedWorkflowID: String = "", commandID: String? = nil) {
      guard let revision = configuration.renameDraft(), let file = revision.snapshot.file else { return }

      values.workflowID = savedWorkflowID
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .workflowCall(
        file.workflowCallTargets(excluding: revision.address.workflowID),
      ))
    }

    func editSentKeystrokes(_ command: Command.KeyboardSequence? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.sentKeystrokes = command?.keys.map { .init(keyCode: $0.keyCode, modifiers: $0.modifiers) } ?? [.init()]
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .sentKeystrokes)
    }

    func newRepeatLastWorkflow() {
      guard let revision = configuration.renameDraft(), let file = revision.snapshot.file else { return }

      do {
        try file.checkRepeatLastWorkflowEligibility(at: revision.address)
        error = nil
        draft = Draft(revision: revision, commandID: nil, kind: .repeatLastWorkflow)
      } catch {
        self.error = error.localizedDescription
      }
    }

    func editMenuBar(_ command: Command.MenuBar? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.menuPath = (command?.tokens ?? [.menuItem(name: "")]).map(MenuBarPathFields.Item.init)
      values.application = command?.application
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .menuBar)
    }

    func editRunShortcut(_ command: Command.Shortcut? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      let savedIdentifier = command?.shortcutIdentifier ?? ""
      values.input = savedIdentifier
      values.shortcutVariableName = command?.variableName ?? ""
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .runShortcut(savedIdentifier: savedIdentifier))
    }

    func editMouseClick(_ anchor: Command.Mouse.Anchor = .center, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.mouseAnchor = anchor
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .mouseClick)
    }

    func editUIElementButton(_ command: Command.UIElement? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.buttonProperty = command?.property ?? .title
      values.input = command?.value ?? ""
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .uiElementButton)
    }
  }
}
