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
      if let action = row.editableNavigation, action != .backSpace {
        return { editSystem(.navigation(action), commandID: row.id) }
      }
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
        guard let command = row.editableOpenCommand else { return nil }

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
      case .text:
        guard let insertion = row.editableTextInsertion else { return nil }

        return { editText(insertion, commandID: row.id) }
      case let .inputSource(command):
        return { editInputSource(command.inputSourceID, commandID: row.id) }
      case .userMode:
        guard let command = row.editableUserMode else { return nil }

        return { editUserMode(command.action, modeID: command.modeID, commandID: row.id) }
      case .keyboardPanel:
        guard let action = row.editableKeyboardPanel else { return nil }

        return { editKeyboardPanel(action, commandID: row.id) }
      default: return automationEdit(row)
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

    func editShell(_ source: String = "", commandID: String? = nil, kind: Draft.Kind = .inlineShell) {
      guard let revision = configuration.renameDraft() else { return }

      values.input = source
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: kind)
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
      values.usesLayoutPlayback = command?.layoutPlayback != nil
      values.layoutPlaybackKeys = command?.layoutPlayback?.keys.map(LayoutPlaybackFields.KeyDraft.init) ?? [.init()]
      values.layoutPlaybackIterations = command?.layoutPlayback?.iterations ?? 1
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

    func editMouseClick(
      _ kind: Command.Mouse.Kind = .click(.focused(.center)), commandID: String? = nil,
    ) {
      guard let revision = configuration.renameDraft() else { return }

      values.mouseKind = kind
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .mouseClick)
    }

    func editUIElementButton(_ command: Command.UIElement? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      let menu = commands.first?.editableMenuBarCommand
      let keyElementChain = ConfigurationFile.canAppendKeyElement(to: commands)
      values.buttonRole = command?.role ?? (keyElementChain ? .wildcard :
        menu != nil && menu?.meta.delay == nil ? .radioButton : .button)
      values.buttonProperty = command?.property ?? (keyElementChain ? .identifier :
        menu == nil ? .title : .description)
      values.input = command?.value ?? ""
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .element(in: commands, adding: commandID == nil))
    }

    func editButtonPredicate(_ predicate: Command.UIElement.ButtonPredicate? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      values.predicateTitles = ["", ""]
      values.buttonPredicateKind = 0
      values.predicateSuffix = ""
      switch predicate {
      case let .menuDescriptionSuffix(value): values.predicateSuffix = value
      case let .anyTitle(titles):
        values.buttonPredicateKind = 1
        values.predicateTitles = titles
      case nil: break
      }
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .buttonPredicate)
    }
  }
}

extension DetailSplit.CommandsSection.Editing {
  fileprivate func automationEdit(_ row: ConfigurationDocument.CommandRow) -> (() -> Void)? {
    switch row.content {
    case .script:
      guard let path = row.editableAppleScriptPath else {
        return inlineScriptEdit(row)
      }

      return { editAppleScriptPath(path, commandID: row.id) }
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

  private func inlineScriptEdit(_ row: ConfigurationDocument.CommandRow) -> (() -> Void)? {
    if let shell = row.editableShellSource {
      if case .path = shell.command.source {
        return { editShell(shell.source, commandID: row.id, kind: .executable) }
      }
      let template = shell.command.shellExecution == .selectionTemplate
      return { editShell(shell.source, commandID: row.id, kind: template ? .selectionTemplate : .inlineShell) }
    }
    if let jxa = row.editableInlineJXA {
      return { editInlineJXA(jxa, commandID: row.id) }
    }
    guard let script = row.editableInlineAppleScript else { return nil }

    return { editInlineAppleScript(script.source, commandID: row.id) }
  }

  private func controlEdit(_ row: ConfigurationDocument.CommandRow) -> (() -> Void)? {
    switch row.content {
    case .mouse:
      guard let command = row.editableMouseClick else { return nil }

      return { editMouseClick(command.kind, commandID: row.id) }
    case .uiElement where ConfigurationFile.canEditUIElements(in: commands):
      guard let command = row.editableUIElementButton else { return nil }

      return { editUIElementButton(command, commandID: row.id) }
    case .buttonPredicate:
      guard let predicate = row.editableButtonPredicate else { return nil }

      return { editButtonPredicate(predicate, commandID: row.id) }
    case .shortcut:
      guard let command = row.editableRunShortcut else { return nil }

      return { editRunShortcut(command, commandID: row.id) }
    default:
      return nil
    }
  }

  func editAppleScriptPath(_ path: String = "", commandID: String? = nil) {
    guard let revision = configuration.renameDraft() else { return }

    values.input = path
    error = nil
    draft = DetailSplit.CommandsSection.Draft(revision: revision, commandID: commandID, kind: .compiledAppleScriptPath)
  }

  func editUserMode(
    _ action: ConfigurationDocument.CommandRow.UserModeAction = .toggle,
    modeID: String? = nil, commandID: String? = nil,
  ) {
    guard let revision = configuration.renameDraft(), let file = revision.snapshot.file else { return }

    let options = file.userModeOptions(configurationID: revision.address.configurationID)
    guard let selection = modeID ?? options.first?.id else { return }

    values.userModeID = selection
    values.userModeAction = action
    error = nil
    draft = DetailSplit.CommandsSection.Draft(revision: revision, commandID: commandID, kind: .userMode(options))
  }
}

extension DetailSplit.CommandsSection.Editing {
  func editKeyboardPanel(
    _ action: ConfigurationDocument.CommandRow.KeyboardPanelAction = .recordMacro,
    commandID: String? = nil,
  ) {
    guard let revision = configuration.renameDraft() else { return }

    values.keyboardPanelAction = action
    error = nil
    draft = DetailSplit.CommandsSection.Draft(revision: revision, commandID: commandID, kind: .keyboardPanel)
  }
}
