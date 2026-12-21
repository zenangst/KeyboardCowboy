import ApplicationCatalog
import Bonzai
import Carbon
import Commands
import Configuration
import InputSourceSystem
import SwiftUI

extension DetailSplit.CommandsSection {
  @ViewBuilder func commandFields(
    _ draft: Draft, form: Binding<Values>, focus: CommandEditorFocus,
  ) -> some View {
    switch draft.kind {
    case .windowFocus: WindowFocusFields(kind: form.kind, initialFocus: focus)
    case .windowTiling: WindowTilingFields(kind: form.tiling, initialFocus: focus)
    case .windowTidy: WindowTidyFields(items: form.tidyRules, initialFocus: focus)
    case .windowManagement: WindowManagementFields(draft: form.windowManagement, initialFocus: focus)
    case .windowSystem: WindowSystemFields(kind: form.windowSystemKind, initialFocus: focus)
    case .text:
      TextCommandFields(
        text: form.input,
        mode: form.textMode,
        insertsReturn: form.textInsertsReturn,
        initialFocus: focus,
      )
    case .inputSource: inputSourceFields(
        selection: form.inputSourceID,
        inputSources: form.wrappedValue.inputSources,
        initialFocus: focus,
      )
    default: destinationFields(draft, form: form, focus: focus)
    }
  }

  @ViewBuilder private func destinationFields(
    _ draft: Draft, form: Binding<Values>, focus: CommandEditorFocus,
  ) -> some View {
    switch draft.kind {
    case .open:
      TextField("Destination", text: form.input, prompt: Text("URL, file path, or $PASTEBOARD"))
        .focused(focus, equals: .editor)
      Text("Use a URL or local path, or include a context variable or $name from an earlier command.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .help(Command.ContextVariable.allCases.map { "$" + $0.rawValue }.joined(separator: ", "))
      AppTargetPicker(application: form.application, mode: .openWith)
      let values = form.wrappedValue
      if Command.Open.canEditSafariTabReuse(path: values.input, application: values.application) {
        Toggle("Reuse Safari Tab", isOn: form.reuseSafariTab)
      }
    case let .application(action):
      AppTargetPicker(
        application: form.application, mode: action == .peek ? .keyboardPeek : .required, initialFocus: focus,
      )
      if action == .open || action == .peek {
        OpenAppOptions(modifiers: form.openAppModifiers, action: action)
      }
      if action == .peek {
        Text("Uses the saved shortcut, which consumes its keystrokes. Changes require activation review.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    default: workflowFields(draft, form: form, focus: focus)
    }
  }

  @ViewBuilder private func workflowFields(
    _ draft: Draft, form: Binding<Values>, focus: CommandEditorFocus,
  ) -> some View {
    switch draft.kind {
    case .appFocus:
      AppFocusFields(values: form.appFocus, initialFocus: focus)
    case .inlineAppleScript:
      InlineAppleScriptFields(source: form.input, initialFocus: focus)
    case let .workflowCall(targets):
      let workflowID = form.wrappedValue.workflowID
      Picker("Target Workflow", selection: form.workflowID) {
        if workflowID.isEmpty, draft.commandID == nil {
          Text(targets.isEmpty ? "No available targets" : "Choose a workflow").tag("")
        } else if !targets.contains(where: { $0.id == workflowID }) {
          Text("Unavailable target: \(workflowID)").tag(workflowID)
        }
        ForEach(targets) { target in
          Text("\(target.configurationName) / \(target.groupName) / \(target.name) (\(target.id))").tag(target.id)
        }
      }
      .pickerStyle(.menu)
      .focused(focus, equals: .editor)
      Text("Manual Only").font(.caption).foregroundStyle(.secondary)
    default: automationFields(draft, form: form, focus: focus)
    }
  }

  @ViewBuilder private func automationFields(
    _ draft: Draft, form: Binding<Values>, focus: CommandEditorFocus,
  ) -> some View {
    switch draft.kind {
    case .sentKeystrokes:
      SentKeystrokeFields(strokes: form.sentKeystrokes, initialFocus: focus)
    case .menuBar:
      AppTargetPicker(application: form.application, mode: .frontmost, initialFocus: focus)
      MenuBarPathFields(items: form.menuPath)
    case .mouseClick:
      MouseClickFields(anchor: form.mouseAnchor, initialFocus: focus)
    case .uiElementButton:
      UIElementButtonFields(property: form.buttonProperty, value: form.input, initialFocus: focus)
    case let .runShortcut(savedIdentifier):
      RunShortcutFields(
        identifier: form.input, variableName: form.shortcutVariableName, savedIdentifier: savedIdentifier,
        initialFocus: focus,
      )
    case .repeatLastWorkflow:
      repeatLastWorkflowDetails()
        .font(.caption)
        .foregroundStyle(.secondary)
    case .activateLastApplication:
      activateLastApplicationDetails()
        .font(.caption)
        .foregroundStyle(.secondary)
    default: EmptyView()
    }
  }

  @ViewBuilder func newCommands(
    _ editing: Editing, notify: @escaping (ConfigurationFile.NotificationAction) -> Void,
  ) -> some View {
    Menu("Window") {
      Button("Next Window") { editing.edit(.moveFocusToNextWindowGlobal) }
      Button("Previous Window") { editing.edit(.moveFocusToPreviousWindowGlobal) }
      Button("Window Tiling") { editing.editTiling(.left) }
      Button("Window Management") { editing.editWindowManagement(.center) }
      Button("Tidy Windows") { editing.editWindowTidy() }
      ForEach(Command.WindowSystem.Kind.allCases, id: \.self) { action in
        Button(action.actionLabel) { editing.editWindowSystem(action) }
      }
    }
    Menu("Input") {
      Button("Insert Text") { editing.editText() }
      Button("Play Keyboard Shortcuts") { editing.editSentKeystrokes() }
      Button("Change Input Source") { editing.editInputSource() }
      Button("Mouse Click") { editing.editMouseClick() }
    }
    Menu("Apps & System") {
      Button("Open") { editing.editOpen() }
      Button("Open App") { editing.editApplication(.open) }
      Button("Close App") { editing.editApplication(.close) }
      Button("Hide App") { editing.editApplication(.hide) }
      Button("Unhide App") { editing.editApplication(.unhide) }
      Button("Activate Last Application") { editing.newActivateLastApplication() }
      Button("Menu Bar") { editing.editMenuBar() }
      let buttonTitle: LocalizedStringKey = commands.isEmpty
        ? "UI Element Button" : "UI Element Button (Empty Workflow Only)"
      Button(buttonTitle) { editing.editUIElementButton() }
        .disabled(!commands.isEmpty)
      ForEach(ConfigurationFile.NotificationAction.allCases, id: \.self) { action in
        Button("\(action.rawValue)…") {
          notify(action)
        }
      }
    }
    Menu("Workflow") {
      Button("Run Shortcut") { editing.editRunShortcut() }
      Button("Inline AppleScript") { editing.editInlineAppleScript() }
      Button("Run Workflow") { editing.editWorkflowCall() }
      Button("Repeat Last Workflow") { editing.newRepeatLastWorkflow() }
    }
  }
}
