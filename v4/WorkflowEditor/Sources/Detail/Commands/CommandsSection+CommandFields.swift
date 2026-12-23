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

    private var pinned: Bool {
      let rows = try? draft.revision.snapshot.file?.workflow(at: draft.revision.address).commands
      return ConfigurationFile.isPinnedUIChain(rows ?? [])
    }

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
        case .inlineAppleScript:
          InlineScriptFields(source: form.input, initialFocus: focus, title: "AppleScript Source")
          Text("Manual Only • Review Activation after saving changes. Run the saved workflow with kc.")
            .font(.caption)
            .foregroundStyle(.secondary)
        case .compiledAppleScriptPath:
          TextField("Compiled AppleScript Path", text: form.input, prompt: Text("/path/to/script.scpt"))
            .focused(focus, equals: .editor)
          Text("Review the saved file before running. Editing the path does not read or run the file.")
            .font(.caption)
            .foregroundStyle(.secondary)
        case .inlineJXA:
          InlineScriptFields(source: form.input, initialFocus: focus, title: "JavaScript for Automation (JXA) Source")
          Text("Manual Only • JXA can control apps through macOS Automation. Review the saved source before running.")
            .font(.caption)
            .foregroundStyle(.secondary)
        case .executable:
          TextField("Absolute Executable Path", text: form.input, prompt: Text("/path/to/executable"))
            .focused(focus, equals: .editor)
          Text("Runs the file directly without arguments. Approval covers the path, not the file contents.")
            .font(.caption)
            .foregroundStyle(.secondary)
        case .fileInterpreter:
          InlineScriptFields(source: form.input, initialFocus: focus, title: "Interpreter Script")
          Text("This script requires a file interpreter. You can edit it, but it cannot run.")
            .font(.caption)
            .foregroundStyle(.secondary)
        case .shellTemplate:
          InlineScriptFields(source: form.input, initialFocus: focus, title: "Disabled Shell Template")
          Text("Runtime interpolation is unavailable. Replace the template with a literal script before enabling.")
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
          let single = pinned
          Toggle("Use Current Keyboard Layout", isOn: form.usesLayoutPlayback)
            .disabled(single)
          if form.wrappedValue.usesLayoutPlayback {
            LayoutPlaybackFields(
              keys: form.layoutPlaybackKeys, iterations: form.layoutPlaybackIterations,
              single: single, initialFocus: focus,
            )
          } else {
            SentKeystrokeFields(strokes: form.sentKeystrokes, single: single, initialFocus: focus)
          }
        case .menuBar:
          AppTargetPicker(application: form.application, mode: .frontmost, initialFocus: focus)
            .disabled(pinned)
          MenuBarPathFields(items: form.menuPath)
        case .mouseClick:
          MouseClickFields(kind: form.mouseKind, leftOnly: pinned, initialFocus: focus)
        case let .uiElementButton(standalone, handoff, manualChain):
          UIElementButtonFields(
            role: form.buttonRole, property: form.buttonProperty, value: form.input,
            standalone: standalone, handoff: handoff, manualChain: manualChain, initialFocus: focus,
          )
        case .buttonPredicate:
          Picker("Match Type", selection: form.buttonPredicateKind) {
            Text("Menu Description Suffix").tag(0)
            Text("Any Button Title").tag(1)
          }
          .pickerStyle(.menu)
          if form.wrappedValue.buttonPredicateKind == 0 {
            TextField("Description Suffix", text: form.predicateSuffix)
          } else {
            ForEach(form.predicateTitles.indices, id: \.self) { index in
              TextField("Button Title \(index + 1)", text: form.predicateTitles[index])
            }
            HStack {
              Button("Add Title") { form.wrappedValue.predicateTitles.append("") }
              Button("Remove Last Title") { form.wrappedValue.predicateTitles.removeLast() }
                .disabled(form.wrappedValue.predicateTitles.count <= 2)
            }
          }
        case .menuButtons:
          TextField("First Button Title", text: form.firstMenuButtonTitle, axis: .vertical)
            .focused(focus, equals: .editor)
          TextField("Second Button Title", text: form.secondMenuButtonTitle, axis: .vertical)
          Text("Manual only. Both buttons must match in the window focused before the menu opens.")
            .font(.caption)
            .foregroundStyle(.secondary)
        case .mouseText:
          TextField("Exact Static Text Value", text: form.input, axis: .vertical)
            .focused(focus, equals: .editor)
          let first = try? draft.revision.snapshot.file?.workflow(at: draft.revision.address).commands.first
          if first?.editableUIElementButton != nil {
            Text("Manual only. Press the pop-up, then click matching text in the same focused window.")
              .font(.caption)
              .foregroundStyle(.secondary)
          } else {
            TextField("Second Static Text Value (Optional)", text: form.secondMouseTextValue, axis: .vertical)
            Text("Manual only. The focused left click runs first in the window focused when the workflow starts.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        case .menuSelection:
          TextField("Exact Button Title", text: form.firstMenuButtonTitle, axis: .vertical)
            .focused(focus, equals: .editor)
          TextField("Pop Up Button Identifier", text: form.popupIdentifier, axis: .vertical)
          TextField("Exact Title (Any Role)", text: form.input, axis: .vertical)
          LayoutPlaybackFields(
            keys: form.layoutPlaybackKeys, iterations: .constant(1), single: true, initialFocus: focus,
          )
          Text("Manual only. Each match and the final key must stay in the original focused window.")
            .font(.caption)
            .foregroundStyle(.secondary)
        case let .finalKey(menu):
          if menu {
            TextField("Exact Static Text Value", text: form.finalKeyText, axis: .vertical)
              .focused(focus, equals: .editor)
          }
          TextField("Exact Button Description", text: form.input, axis: .vertical)
          LayoutPlaybackFields(
            keys: form.layoutPlaybackKeys, iterations: .constant(1), single: true, initialFocus: focus,
          )
          Text("Manual only. Press the unique button, then send one key in the same focused window.")
            .font(.caption)
            .foregroundStyle(.secondary)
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
        case let .userMode(options):
          Picker("User Mode", selection: form.userModeID) {
            let selected = form.wrappedValue.userModeID
            if !options.contains(where: { $0.id == selected }) {
              Text("Unavailable (\(selected))").tag(selected)
            }
            ForEach(options, id: \.id) { option in
              Text("\(option.name) (\(option.id))").tag(option.id)
            }
          }
          Picker("Action", selection: form.userModeAction) {
            ForEach(ConfigurationDocument.CommandRow.UserModeAction.allCases, id: \.self) { action in
              Text(action.rawValue.capitalized).tag(action)
            }
          }
        case .keyboardPanel:
          if draft.commandID == nil {
            Picker("Action", selection: form.keyboardPanelAction) {
              ForEach(ConfigurationDocument.CommandRow.KeyboardPanelAction.allCases, id: \.self) { action in
                Text(action.label).tag(action)
              }
            }
          } else if form.wrappedValue.keyboardPanelAction == .windowSwitcher {
            Text("Shows the keyboard window switcher. It has no options.")
              .font(.caption)
              .foregroundStyle(.secondary)
          } else {
            Picker("Action", selection: form.keyboardPanelAction) {
              Text(ConfigurationDocument.CommandRow.KeyboardPanelAction.recordMacro.label)
                .tag(ConfigurationDocument.CommandRow.KeyboardPanelAction.recordMacro)
              Text(ConfigurationDocument.CommandRow.KeyboardPanelAction.removeMacro.label)
                .tag(ConfigurationDocument.CommandRow.KeyboardPanelAction.removeMacro)
            }
          }
          Text("Requires a reviewed keyboard binding; it cannot be run manually.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
  }
}

extension ConfigurationDocument.CommandRow.KeyboardPanelAction {
  var label: String {
    switch self {
    case .recordMacro: "Record Macro"
    case .removeMacro: "Remove Macro"
    case .windowSwitcher: "Window Switcher"
    }
  }
}
