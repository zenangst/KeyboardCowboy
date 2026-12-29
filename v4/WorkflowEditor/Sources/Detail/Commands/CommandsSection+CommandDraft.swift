import ApplicationCatalog
import Bonzai
import Carbon
import Commands
import Configuration
import InputSourceSystem
import SwiftUI

extension DetailSplit.CommandsSection {
  struct Draft {
    enum Kind {
      case windowFocus, text, inputSource, workflowCall([ConfigurationFile.WorkflowCallTarget])
      case open(savedReuse: Bool)
      case application(Command.Application.Action)
      case sentKeystrokes, windowTiling, windowTidy, windowManagement, menuBar
      case mouseClick, mouseText, buttonPredicate, menuButtons, menuSelection, finalKey(menu: Bool)
      case uiElementButton(standalone: Bool, handoff: Bool = false, manualChain: Bool = false)
      case windowSystem, inlineAppleScript, compiledAppleScriptPath, inlineJXA
      case inlineShell, executable, shellTemplate, fileInterpreter(disabledStep: Bool)
      case system(ConfigurationFile.SystemCommand)
      case runShortcut(savedIdentifier: String)
      case repeatLastWorkflow, activateLastApplication
      case userMode([(id: String, name: String)])
      case keyboardPanel

      static func shell(_ command: Command.Script) -> Self {
        if case .path = command.source { return .executable }
        if command.shellExecution == .fileInterpreter { return .fileInterpreter(disabledStep: !command.meta.isEnabled) }
        return command.shellExecution?.isTemplate == true ? .shellTemplate : .inlineShell
      }
    }

    let revision: EditorConfiguration.RenameDraft
    let commandID: String?
    let kind: Kind
    var shellEdit: EditorConfiguration.ShellEditDraft?

    var title: String {
      switch kind {
      case .windowFocus: commandID == nil ? "New Window Command" : "Edit Window Command"
      case .windowTiling: commandID == nil ? "New Window Tiling Command" : "Edit Window Tiling Command"
      case .windowTidy: commandID == nil ? "New Tidy Windows Command" : "Edit Tidy Windows Command"
      case .windowManagement: commandID == nil ? "New Window Management Command" : "Edit Window Management Command"
      case .windowSystem: commandID == nil ? "New Window System Command" : "Edit Window System Command"
      case .text: commandID == nil ? "New Insert Text Command" : "Edit Insert Text"
      case .inputSource: commandID == nil ? "New Input Source Command" : "Edit Input Source Command"
      case .open: commandID == nil ? "New Open Command" : "Edit Open Command"
      case let .application(action): "\(commandID == nil ? "New" : "Edit") \(action.displayValue) App"
      case .inlineAppleScript: commandID == nil ? "New Inline AppleScript" : "Edit Inline AppleScript"
      case .compiledAppleScriptPath: commandID == nil ? "New Compiled AppleScript" : "Edit Compiled AppleScript"
      case .inlineJXA:
        commandID == nil ? "New Inline JavaScript for Automation (JXA)" : "Edit Inline JavaScript for Automation (JXA)"
      case .inlineShell: commandID == nil ? "New Inline Shell Script" : "Edit Inline Shell Script"
      case .shellTemplate: "Edit Disabled Shell Template"
      case .fileInterpreter: "Edit Disabled Interpreter Script"
      case .executable: commandID == nil ? "New Executable File" : "Edit Executable File"
      case let .system(command): commandID == nil ? "New \(command.name) Command" : "Edit \(command.name)"
      case .workflowCall: commandID == nil ? "New Run Workflow" : "Edit Run Workflow"
      case .sentKeystrokes: commandID == nil ? "New Send Keystrokes Command" : "Edit Keystrokes"
      case .menuBar: commandID == nil ? "New Menu Bar Command" : "Edit Menu Bar Command"
      case .mouseClick: commandID == nil ? "New Mouse Click" : "Edit Mouse Click"
      case .uiElementButton: commandID == nil ? "New UI Element" : "Edit UI Element"
      case .buttonPredicate: commandID == nil ? "New UI Element Predicate" : "Edit UI Element Predicate"
      case .menuButtons: "Add Pinned Menu Buttons"
      case .mouseText: "Add Static Text"
      case .finalKey: "Add Pinned Final Key"
      case .menuSelection: "Add Pinned Menu Selection"
      case .runShortcut: commandID == nil ? "New Run Shortcut" : "Edit Run Shortcut"
      case .repeatLastWorkflow: "Repeat Last Workflow"
      case .activateLastApplication: "New Activate Last Application Command"
      case .userMode: commandID == nil ? "New User Mode Command" : "Edit User Mode Command"
      case .keyboardPanel: commandID == nil ? "New Keyboard Panel Command" : "Edit Keyboard Panel Command"
      }
    }

    @MainActor func reviewedKind(
      _ revision: EditorConfiguration.RenameDraft, workflow: ConfigurationDocument.Workflow,
    ) throws -> Kind {
      let draft = self
      guard let file = revision.snapshot.file else { throw ConfigurationWriter.SaveError.unsupportedSource }

      if draft.commandID == nil, DetailSplit.CommandsSection.hasStandaloneButton(workflow.commands) ||
        ConfigurationFile.canEditUIElements(in: workflow.commands) {
        guard case .uiElementButton = draft.kind else { throw EditorConfiguration.CommandDraftError.standaloneButton }
      }

      let reviewedKind: Draft.Kind
      switch draft.kind {
      case .buttonPredicate:
        try checkButtonPredicate(workflow: workflow)
        return kind
      case .workflowCall:
        reviewedKind = .workflowCall(file.workflowCallTargets(excluding: revision.address.workflowID))
      case .userMode:
        reviewedKind = .userMode(file.userModeOptions(configurationID: revision.address.configurationID))
      case .repeatLastWorkflow:
        try file.checkRepeatLastWorkflowEligibility(at: revision.address)
        reviewedKind = draft.kind
      case .application(.peek):
        try checkPeek(in: file, at: revision.address)
        reviewedKind = draft.kind
      default:
        return try reviewedOtherKind(workflow: workflow)
      }
      return reviewedKind
    }

    private func reviewedOtherKind(workflow: ConfigurationDocument.Workflow) throws -> Kind {
      let draft = self
      switch draft.kind {
      case .menuButtons, .mouseText, .finalKey, .menuSelection: return try reviewedChain(workflow.commands)
      case .uiElementButton:
        if draft.commandID == nil, !ConfigurationFile.canAppendUIElement(to: workflow.commands) {
          throw ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow
        }
        if draft.commandID != nil, !ConfigurationFile.canEditUIElements(in: workflow.commands) {
          throw ConfigurationWriter.SaveError.unsupportedUIElementButton
        }
        return .element(in: workflow.commands, adding: commandID == nil)
      case .keyboardPanel: return try reviewedKeyboardPanel(workflow: workflow)
      case .compiledAppleScriptPath:
        if let commandID,
           workflow.commands.first(where: { $0.id == commandID })?.editableAppleScriptPath == nil {
          throw ConfigurationWriter.SaveError.unsupportedSource
        }
        return draft.kind
      default: return draft.kind
      }
    }

    private func reviewedKeyboardPanel(workflow: ConfigurationDocument.Workflow) throws -> Kind {
      if commandID == nil, !workflow.commands.isEmpty {
        throw ConfigurationWriter.SaveError.unsupportedSource
      }
      if let commandID,
         workflow.commands.first(where: { $0.id == commandID })?.editableKeyboardPanel == nil {
        throw ConfigurationWriter.SaveError.unsupportedSource
      }

      return kind
    }

    private func checkButtonPredicate(workflow: ConfigurationDocument.Workflow) throws {
      let canCreate = commandID == nil && workflow.commands.isEmpty
      let canEdit = commandID != nil && workflow.commands.count == 1 &&
        workflow.commands.first?.id == commandID && workflow.commands.first?.editableButtonPredicate != nil
      guard canCreate || canEdit else { throw ConfigurationWriter.SaveError.unsupportedUIElementButton }
    }

    private func checkPeek(in file: ConfigurationFile, at address: ConfigurationWriter.WorkflowAddress) throws {
      guard let commandID else { return try file.checkKeyboardPeekEligibility(at: address) }
      guard file.editableKeyboardPeek(at: address, commandID: commandID) != nil else {
        throw ConfigurationWriter.SaveError.unsupportedKeyboardPeek
      }
    }
  }

  @MainActor struct Values {
    var kind: Command.WindowFocus.Kind = .moveFocusToNextWindowGlobal
    var tiling: Command.WindowTiling.Kind = .left
    var tidyRules: [WindowTidyFields.Item] = []
    var windowManagement = WindowManagementFields.Draft(.center)
    var windowSystemKind: Command.WindowSystem.Kind = .fillAllOpenWindows
    var spaceOption = false
    var input = ""
    var userModeID = ""
    var userModeAction: ConfigurationDocument.CommandRow.UserModeAction = .toggle
    var keyboardPanelAction: ConfigurationDocument.CommandRow.KeyboardPanelAction = .recordMacro
    var textMode: Command.Text.Insertion.Mode = .instant
    var textInsertsReturn = false
    var application: ApplicationCatalog.Application?
    var reuseSafariTab = false
    var openAppModifiers: Set<Command.Application.Modifier> = []
    var workflowID = ""
    var inputSourceID = ""
    var inputSources: [InputSource] = []
    var sentKeystrokes: [SentKeystrokeFields.Stroke] = []
    var usesLayoutPlayback = false
    var layoutPlaybackKeys: [LayoutPlaybackFields.KeyDraft] = []
    var layoutPlaybackIterations = 1
    var menuPath: [MenuBarPathFields.Item] = []
    var mouseKind: Command.Mouse.Kind = .click(.focused(.center))
    var buttonRole: Command.UIElement.Role = .button
    var buttonProperty: Command.UIElement.Property = .title
    var buttonPredicateKind = 0
    var predicateSuffix = ""
    var predicateTitles = ["", ""]
    var firstMenuButtonTitle = ""
    var secondMenuButtonTitle = ""
    var secondMouseTextValue = ""
    var finalKeyText = ""
    var popupIdentifier = ""
    var shortcutVariableName = ""
    func canSave(_ kind: Draft.Kind) -> Bool {
      switch kind {
      case .windowFocus, .windowTiling, .repeatLastWorkflow, .activateLastApplication, .mouseClick, .windowSystem,
           .keyboardPanel:
        true
      case let .userMode(options): options.contains { $0.id == userModeID }
      case .windowManagement: windowManagement.kind != nil
      case .windowTidy: tidyRules.allSatisfy(\.rule.isValid)
      case .text, .open: !input.isEmpty
      case .application: application != nil
      case .buttonPredicate:
        validPredicate
      case .mouseText, .menuButtons, .finalKey, .menuSelection: validChain(kind)
      default: validInput(kind)
      }
    }

    private var validPredicate: Bool {
      if buttonPredicateKind == 0 { return Command.UIElement.isValidMatchValue(predicateSuffix) }

      return predicateTitles.count >= 2 && predicateTitles.allSatisfy(Command.UIElement.isValidMatchValue)
    }

    private func validInput(_ kind: Draft.Kind) -> Bool {
      switch kind {
      case .inlineAppleScript, .inlineJXA, .inlineShell, .compiledAppleScriptPath, .executable, .shellTemplate,
           .fileInterpreter:
        validScriptSource(kind)
      case let .system(command): systemCommand(command) != nil
      case .inputSource: inputSources.contains { $0.id == inputSourceID }
      case let .workflowCall(targets): targets.contains { $0.id == workflowID }
      case .sentKeystrokes:
        usesLayoutPlayback
          ? LayoutPlaybackFields.validPlayback(keys: layoutPlaybackKeys, iterations: layoutPlaybackIterations) != nil
          : SentKeystrokeFields.validKeys(in: sentKeystrokes) != nil
      case .menuBar: !menuPath.isEmpty && menuPath.allSatisfy(\.isValid)
      case let .uiElementButton(standalone, _, manualChain):
        (standalone || manualChain || buttonRole != .staticText) && Command.UIElement.isValidMatchValue(input)
      case .runShortcut: !input.isEmpty
      default: false
      }
    }

    private func validScriptSource(_ kind: Draft.Kind) -> Bool {
      switch kind {
      case .inlineAppleScript: ConfigurationFile.isValidInlineAppleScriptSource(input)
      case .inlineJXA: ConfigurationFile.isValidInlineJXASource(input)
      case .inlineShell: ConfigurationFile.isValidLiteralInlineShellSource(input)
      case let .fileInterpreter(disabledStep):
        ConfigurationFile.isFileInterpreterSource(input, disabledStep: disabledStep)
      case .shellTemplate:
        ConfigurationFile.isValidShellTemplateEdit(input)
      case .compiledAppleScriptPath: ConfigurationFile.isValidAppleScriptPath(input)
      case .executable:
        Command.Script.isAbsoluteExecutablePath(input) && ConfigurationFile.isValidLiteralInlineShellSource(input)
      default: false
      }
    }

    func save(_ draft: Draft, configuration: EditorConfiguration) async throws {
      switch draft.kind {
      case .windowFocus:
        try await configuration.saveWindowFocus(draft.revision, commandID: draft.commandID, kind: kind)
      case .windowTiling:
        try await configuration.saveWindowTiling(draft.revision, commandID: draft.commandID, kind: tiling)
      case .windowTidy:
        try await configuration.saveWindowTidy(draft.revision, commandID: draft.commandID, rules: tidyRules.map(\.rule))
      case .windowManagement:
        guard let windowManagementKind = windowManagement.kind
        else { throw ConfigurationWriter.SaveError.unsupportedWindowManagement }

        try await configuration.saveWindowManagement(
          draft.revision,
          commandID: draft.commandID,
          kind: windowManagementKind,
        )
      case .windowSystem:
        try await configuration.saveWindowSystem(draft.revision, commandID: draft.commandID, kind: windowSystemKind)
      case .text:
        let textActions: Set<Command.Text.Insertion.Action> = textInsertsReturn ? [.insertEnter] : []
        try await configuration.saveCommandText(
          draft.revision, commandID: draft.commandID, input: input, mode: textMode, actions: textActions,
        )
      case .inputSource:
        try await configuration.saveInputSource(
          draft.revision,
          commandID: draft.commandID,
          inputSourceID: inputSourceID,
        )
      default: try await saveUserModeOrApplication(draft, configuration: configuration)
      }
    }

    private func saveUserModeOrApplication(_ draft: Draft, configuration: EditorConfiguration) async throws {
      switch draft.kind {
      case .userMode:
        try await configuration.saveUserMode(
          draft.revision, commandID: draft.commandID, action: userModeAction, modeID: userModeID,
        )
      case .keyboardPanel:
        try await configuration.saveKeyboardPanel(
          draft.revision, commandID: draft.commandID, action: keyboardPanelAction,
        )
      default: try await saveApplication(draft, configuration: configuration)
      }
    }

    private func saveApplication(_ draft: Draft, configuration: EditorConfiguration) async throws {
      switch draft.kind {
      case let .open(savedReuse):
        try await configuration.saveOpenCommand(
          draft.revision, commandID: draft.commandID, path: input, application: application,
          reuseBrowserTab: reuseSafariTab == savedReuse ? nil : reuseSafariTab,
        )
      case .application(.peek):
        guard let application else {
          throw ConfigurationWriter.SaveError.unsupportedKeyboardPeek
        }

        try await configuration.saveKeyboardPeek(
          draft.revision, commandID: draft.commandID, application: application, modifiers: openAppModifiers,
        )
      case let .application(action):
        guard let application else { throw ConfigurationWriter.SaveError.invalidOpenApplication }

        try await configuration.saveApplicationCommand(
          draft.revision, commandID: draft.commandID, action: action, application: application,
          modifiers: openAppModifiers,
        )
      default: try await saveScriptOrSystem(draft, configuration: configuration)
      }
    }

    private func saveScriptOrSystem(_ draft: Draft, configuration: EditorConfiguration) async throws {
      switch draft.kind {
      case let .system(template):
        guard let command = systemCommand(template) else { throw ConfigurationWriter.SaveError.unsupportedSource }

        try await configuration.saveSystemCommand(draft.revision, commandID: draft.commandID, command: command)
      case .inlineAppleScript:
        try await configuration.saveInlineAppleScript(draft.revision, commandID: draft.commandID, source: input)
      case .compiledAppleScriptPath:
        try await configuration.saveAppleScriptPath(draft.revision, commandID: draft.commandID, path: input)
      case .inlineJXA:
        try await configuration.saveInlineJXA(draft.revision, commandID: draft.commandID, source: input)
      case .inlineShell, .shellTemplate, .fileInterpreter:
        try await configuration.saveShell(draft.revision, commandID: draft.commandID, source: input, executable: false)
      case .executable:
        try await configuration.saveShell(draft.revision, commandID: draft.commandID, source: input, executable: true)
      case .workflowCall:
        try await configuration.saveWorkflowCall(draft.revision, commandID: draft.commandID, workflowID: workflowID)
      default: try await saveAutomation(draft, configuration: configuration)
      }
    }

    private func saveAutomation(_ draft: Draft, configuration: EditorConfiguration) async throws {
      switch draft.kind {
      case .sentKeystrokes: try await saveKeystrokes(draft, configuration: configuration)
      case .menuBar:
        try await configuration.saveMenuBar(
          draft.revision, commandID: draft.commandID, tokens: menuPath.map(\.token), application: application,
        )
      case .mouseClick:
        try await configuration.saveMouseClick(draft.revision, commandID: draft.commandID, kind: mouseKind)
      case .uiElementButton:
        try await configuration.saveUIElementButton(
          draft.revision, commandID: draft.commandID, role: buttonRole, property: buttonProperty, value: input,
        )
      case .buttonPredicate:
        let predicate: Command.UIElement.ButtonPredicate = buttonPredicateKind == 0
          ? .menuDescriptionSuffix(predicateSuffix)
          : .anyTitle(predicateTitles)
        try await configuration.saveButtonPredicate(draft.revision, commandID: draft.commandID, predicate: predicate)
      case .menuButtons, .mouseText, .finalKey, .menuSelection: try await saveChain(draft, configuration: configuration)
      case .runShortcut:
        try await configuration.saveRunShortcut(
          draft.revision, commandID: draft.commandID, shortcutIdentifier: input, variableName: shortcutVariableName,
        )
      case .repeatLastWorkflow:
        try await configuration.addRepeatLastWorkflow(draft.revision)
      case .activateLastApplication:
        try await configuration.addActivateLastApplication(draft.revision)
      default: throw ConfigurationWriter.SaveError.unsupportedSource
      }
    }

    private func saveKeystrokes(_ draft: Draft, configuration: EditorConfiguration) async throws {
      if usesLayoutPlayback {
        guard let playback = LayoutPlaybackFields.validPlayback(
          keys: layoutPlaybackKeys, iterations: layoutPlaybackIterations,
        ) else { throw ConfigurationWriter.SaveError.invalidSentKeystrokes }

        try await configuration.saveLayoutPlayback(draft.revision, commandID: draft.commandID, playback: playback)
      } else {
        guard let keys = SentKeystrokeFields.validKeys(in: sentKeystrokes) else {
          throw ConfigurationWriter.SaveError.invalidSentKeystrokes
        }

        try await configuration.saveSentKeystrokes(draft.revision, commandID: draft.commandID, keys: keys)
      }
    }
  }
}
