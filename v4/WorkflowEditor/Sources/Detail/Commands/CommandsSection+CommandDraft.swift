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
      case mouseClick, uiElementButton
      case windowSystem, appFocus, inlineAppleScript, inlineJXA, inlineShell
      case system(ConfigurationFile.SystemCommand)
      case runShortcut(savedIdentifier: String)
      case repeatLastWorkflow, activateLastApplication
    }

    let revision: EditorConfiguration.RenameDraft
    let commandID: String?
    let kind: Kind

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
      case .appFocus: "Edit App Focus (Deprecated)"
      case .inlineAppleScript: commandID == nil ? "New Inline AppleScript" : "Edit Inline AppleScript"
      case .inlineJXA:
        commandID == nil ? "New Inline JavaScript for Automation (JXA)" : "Edit Inline JavaScript for Automation (JXA)"
      case .inlineShell: commandID == nil ? "New Inline Shell Script" : "Edit Inline Shell Script"
      case let .system(command): "New \(command.name) Command"
      case .workflowCall: commandID == nil ? "New Run Workflow" : "Edit Run Workflow"
      case .sentKeystrokes: commandID == nil ? "New Send Keystrokes Command" : "Edit Keystrokes"
      case .menuBar: commandID == nil ? "New Menu Bar Command" : "Edit Menu Bar Command"
      case .mouseClick: commandID == nil ? "New Mouse Click" : "Edit Mouse Click"
      case .uiElementButton: commandID == nil ? "New UI Element Button" : "Edit UI Element Button"
      case .runShortcut: commandID == nil ? "New Run Shortcut" : "Edit Run Shortcut"
      case .repeatLastWorkflow: "Repeat Last Workflow"
      case .activateLastApplication: "New Activate Last Application Command"
      }
    }

    @MainActor func reviewedKind(
      _ revision: EditorConfiguration.RenameDraft, workflow: ConfigurationDocument.Workflow,
    ) throws -> Kind {
      let draft = self
      guard let file = revision.snapshot.file else { throw ConfigurationWriter.SaveError.unsupportedSource }

      if draft.commandID == nil, DetailSplit.CommandsSection.hasStandaloneButton(workflow.commands) {
        throw EditorConfiguration.CommandDraftError.standaloneButton
      }

      let reviewedKind: Draft.Kind
      switch draft.kind {
      case .workflowCall:
        reviewedKind = .workflowCall(file.workflowCallTargets(excluding: revision.address.workflowID))
      case .repeatLastWorkflow:
        try file.checkRepeatLastWorkflowEligibility(at: revision.address)
        reviewedKind = draft.kind
      case .application(.peek):
        try checkPeek(in: file, at: revision.address)
        reviewedKind = draft.kind
      case .uiElementButton:
        if draft.commandID == nil, !workflow.commands.isEmpty {
          throw ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow
        }
        if draft.commandID != nil, workflow.commands.count != 1 {
          throw ConfigurationWriter.SaveError.unsupportedUIElementButton
        }
        reviewedKind = draft.kind
      default:
        reviewedKind = draft.kind
      }
      return reviewedKind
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
    var appFocus = AppFocusFields.Values()
    var input = ""
    var textMode: Command.Text.Insertion.Mode = .instant
    var textInsertsReturn = false
    var application: ApplicationCatalog.Application?
    var reuseSafariTab = false
    var openAppModifiers: Set<Command.Application.Modifier> = []
    var workflowID = ""
    var inputSourceID = ""
    var inputSources: [InputSource] = []
    var sentKeystrokes: [SentKeystrokeFields.Stroke] = []
    var menuPath: [MenuBarPathFields.Item] = []
    var mouseAnchor: Command.Mouse.Anchor = .center
    var buttonProperty: Command.UIElement.Property = .title
    var shortcutVariableName = ""
    func canSave(_ kind: Draft.Kind) -> Bool {
      switch kind {
      case .windowFocus, .windowTiling, .repeatLastWorkflow, .activateLastApplication, .mouseClick, .windowSystem: true
      case .windowManagement: windowManagement.kind != nil
      case .windowTidy: tidyRules.allSatisfy(\.rule.isValid)
      case .text, .open: !input.isEmpty
      case .application: application != nil
      case .appFocus: appFocus.bundleIdentifier != nil
      default: validInput(kind)
      }
    }

    private func validInput(_ kind: Draft.Kind) -> Bool {
      switch kind {
      case .inlineAppleScript, .inlineJXA, .inlineShell: validScriptSource(kind)
      case let .system(command): systemCommand(command) != nil
      case .inputSource: inputSources.contains { $0.id == inputSourceID }
      case let .workflowCall(targets): targets.contains { $0.id == workflowID }
      case .sentKeystrokes: SentKeystrokeFields.validKeys(in: sentKeystrokes) != nil
      case .menuBar: !menuPath.isEmpty && menuPath.allSatisfy(\.isValid)
      case .uiElementButton: Command.UIElement.isValidMatchValue(input)
      case .runShortcut: !input.isEmpty
      default: false
      }
    }

    private func validScriptSource(_ kind: Draft.Kind) -> Bool {
      switch kind {
      case .inlineAppleScript: ConfigurationFile.isValidInlineAppleScriptSource(input)
      case .inlineJXA: ConfigurationFile.isValidInlineJXASource(input)
      case .inlineShell: ConfigurationFile.isValidLiteralInlineShellSource(input)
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
      case .appFocus:
        guard let bundleIdentifier = appFocus.bundleIdentifier else {
          throw ConfigurationWriter.SaveError.invalidAppFocusTarget
        }

        try await configuration.saveAppFocus(
          draft.revision, commandID: draft.commandID, bundleIdentifier: bundleIdentifier,
          tiling: appFocus.tiling,
          options: (createNewWindow: appFocus.createNewWindow, hideOtherApps: appFocus.hideOtherApps),
        )
      default: try await saveScriptOrSystem(draft, configuration: configuration)
      }
    }

    private func saveScriptOrSystem(_ draft: Draft, configuration: EditorConfiguration) async throws {
      switch draft.kind {
      case let .system(template):
        guard let command = systemCommand(template) else { throw ConfigurationWriter.SaveError.unsupportedSource }

        try await configuration.addSystemCommand(draft.revision, command: command)
      case .inlineAppleScript:
        try await configuration.saveInlineAppleScript(draft.revision, commandID: draft.commandID, source: input)
      case .inlineJXA:
        try await configuration.saveInlineJXA(draft.revision, commandID: draft.commandID, source: input)
      case .inlineShell:
        try await configuration.saveInlineShell(draft.revision, commandID: draft.commandID, source: input)
      case .workflowCall:
        try await configuration.saveWorkflowCall(draft.revision, commandID: draft.commandID, workflowID: workflowID)
      default: try await saveAutomation(draft, configuration: configuration)
      }
    }

    private func saveAutomation(_ draft: Draft, configuration: EditorConfiguration) async throws {
      switch draft.kind {
      case .sentKeystrokes:
        guard let keys = SentKeystrokeFields.validKeys(in: sentKeystrokes) else {
          throw ConfigurationWriter.SaveError.invalidSentKeystrokes
        }

        try await configuration.saveSentKeystrokes(draft.revision, commandID: draft.commandID, keys: keys)
      case .menuBar:
        try await configuration.saveMenuBar(
          draft.revision, commandID: draft.commandID, tokens: menuPath.map(\.token), application: application,
        )
      case .mouseClick:
        try await configuration.saveMouseClick(draft.revision, commandID: draft.commandID, anchor: mouseAnchor)
      case .uiElementButton:
        try await configuration.saveUIElementButton(
          draft.revision, commandID: draft.commandID, property: buttonProperty, value: input,
        )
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
  }
}
