import ApplicationCatalog
import Bonzai
import Carbon
import Commands
import Configuration
import InputSourceSystem
import SwiftUI

extension DetailSplit {
  @Injectable
  struct CommandFields: View {
    let draft: CommandsSection.Draft
    let form: Binding<CommandsSection.Values>
    let focus: CommandEditorFocus

    var content: some View {
      VStack {
        switch draft.kind {
        case .windowFocus: WindowFocusFields(kind: form.kind, initialFocus: focus)
        case .windowTiling: WindowTilingFields(kind: form.tiling, initialFocus: focus)
        case .windowTidy: WindowTidyFields(items: form.tidyRules, initialFocus: focus)
        case .windowManagement: WindowManagementFields(draft: form.windowManagement, initialFocus: focus)
        case .windowSystem: WindowSystemFields(kind: form.windowSystemKind, initialFocus: focus)
        case let .system(command): SystemCommandFields(command: command, form: form, focus: focus)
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
        case .appFocus:
          AppFocusFields(values: form.appFocus, initialFocus: focus)
        case .inlineAppleScript:
          InlineScriptFields(source: form.input, initialFocus: focus, title: "AppleScript Source")
          Text("Manual Only • Review Activation after saving changes. Run the saved workflow with kc.")
            .font(.caption)
            .foregroundStyle(.secondary)
        case .inlineJXA:
          InlineScriptFields(source: form.input, initialFocus: focus, title: "JavaScript for Automation (JXA) Source")
          Text("Manual Only • JXA can control apps through macOS Automation. Review the saved source before running.")
            .font(.caption)
            .foregroundStyle(.secondary)
        case .inlineShell:
          InlineScriptFields(source: form.input, initialFocus: focus, title: "Shell Script Source")
          Text("Saving does not grant permission to run. Review the saved shell script separately.")
            .font(.caption)
            .foregroundStyle(.secondary)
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
          CommandDetails.repeatLastWorkflow
            .font(.caption)
            .foregroundStyle(.secondary)
        case .activateLastApplication:
          CommandDetails.activateLastApplication
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
  }
}
