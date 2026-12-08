import ApplicationCatalog
import Bonzai
import Carbon
import Commands
import Configuration
import InputSourceSystem
import SwiftUI

extension DetailSplit {
  struct CommandsSection: View {
    private struct Draft {
      enum Kind {
        case windowFocus, text, inputSource, open, openApp, workflowCall([ConfigurationFile.WorkflowCallTarget])
        case sentKeystrokes, windowTiling, windowTidy, windowManagement, menuBar
        case mouseClick, uiElementButton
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
        case .text: commandID == nil ? "New Text Command" : "Edit Text Command"
        case .inputSource: commandID == nil ? "New Input Source Command" : "Edit Input Source Command"
        case .open: commandID == nil ? "New Open Command" : "Edit Open Command"
        case .openApp: commandID == nil ? "New Open App" : "Edit Open App"
        case .workflowCall: commandID == nil ? "New Run Workflow" : "Edit Run Workflow"
        case .sentKeystrokes: commandID == nil ? "New Send Keystrokes Command" : "Edit Sent Keystrokes"
        case .menuBar: commandID == nil ? "New Menu Bar Command" : "Edit Menu Bar Command"
        case .mouseClick: commandID == nil ? "New Mouse Click" : "Edit Mouse Click"
        case .uiElementButton: commandID == nil ? "New UI Element Button" : "Edit UI Element Button"
        case .runShortcut: commandID == nil ? "New Run Shortcut" : "Edit Run Shortcut"
        case .repeatLastWorkflow: "Repeat Last Workflow"
        case .activateLastApplication: "New Activate Last Application Command"
        }
      }
    }

    private struct Removal {
      let revision: EditorConfiguration.RenameDraft
      let commandID: String
      let name: String
    }

    @Environment(EditorConfiguration.self) private var configuration
    @Environment(\.brand) private var brand
    @State private var draft: Draft?
    @State private var removal: Removal?
    @State private var dismissNotificationDraft: EditorConfiguration.RenameDraft?
    @State private var kind: Command.WindowFocus.Kind = .moveFocusToNextWindowGlobal
    @State private var tiling: Command.WindowTiling.Kind = .left
    @State private var tidyRules: [WindowTidyFields.Item] = []
    @State private var windowManagementKind: Command.WindowManagement.Kind = .center
    @State private var input = ""
    @State private var application: ApplicationCatalog.Application?
    @State private var openAppModifiers: Set<Command.Application.Modifier> = []
    @State private var workflowID = ""
    @State private var inputSourceID = ""
    @State private var inputSources: [InputSource] = []
    @State private var isSaving = false
    @State private var error: String?
    @State private var sentKeystrokes: [SentKeystrokeFields.Stroke] = []
    @State private var menuPath: [MenuBarPathFields.Item] = []
    @State private var mouseAnchor: Command.Mouse.Anchor = .center
    @State private var buttonProperty: Command.UIElement.Property = .title
    @State private var shortcutVariableName = ""

    let commands: [ConfigurationDocument.CommandRow]

    private var hasStandaloneButton: Bool {
      guard commands.count == 1, let row = commands.first, row.isEnabled != false,
            case let .uiElement(command) = row.content
      else { return false }

      return command.meta.isEnabled && command.isValid
    }

    var body: some View {
      let commandsByID = Dictionary(grouping: commands, by: \.id)
      let revision = configuration.renameDraft()
      let canReorder = revision.flatMap { $0.snapshot.file?.canReorderCommands(at: $0.address) } == true
      VStack {
        HStack {
          Text("Commands").font(.headline)
          Spacer()
          if configuration.canRenameWorkflow {
            Menu {
              Menu("Window") {
                Button("Next Window") { edit(.moveFocusToNextWindowGlobal) }
                Button("Previous Window") { edit(.moveFocusToPreviousWindowGlobal) }
                Button("Window Tiling") { editTiling(.left) }
                Button("Window Management") { editWindowManagement(.center) }
                Button("Tidy Windows") { editWindowTidy() }
              }
              Menu("Input") {
                Button("Insert Text") { editText() }
                Button("Send Keystrokes") { editSentKeystrokes() }
                Button("Change Input Source") { editInputSource() }
                Button("Mouse Click") { editMouseClick() }
              }
              Menu("Apps & System") {
                Button("Open") { editAppTarget(.open, application: nil, commandID: nil) }
                Button("Open App") { newOpenApp() }
                Button("Activate Last Application") { newActivateLastApplication() }
                Button("Menu Bar") { editMenuBar() }
                let buttonTitle: LocalizedStringKey = commands.isEmpty
                  ? "UI Element Button" : "UI Element Button (Empty Workflow Only)"
                Button(buttonTitle) { editUIElementButton() }
                  .disabled(!commands.isEmpty)
                Button("Dismiss Notification…") {
                  dismissNotificationDraft = configuration.renameDraft()
                  error = nil
                }
              }
              Menu("Workflow") {
                Button("Run Shortcut") { editRunShortcut() }
                Button("Run Workflow") { editWorkflowCall() }
                Button("Repeat Last Workflow") { newRepeatLastWorkflow() }
              }
            } label: {
              Label("New Command", systemImage: "plus")
            }
            .disabled(draft != nil || isSaving || hasStandaloneButton)
          }
        }
        .alert("Add Dismiss Notification?", isPresented: Binding(
          get: { dismissNotificationDraft != nil },
          set: { if !$0 { dismissNotificationDraft = nil } },
        ), presenting: dismissNotificationDraft) { revision in
          Button("Cancel", role: .cancel) {}
          Button("Save") { addDismissNotification(revision) }
        } message: { _ in
          Text("When run manually, this command dismisses one notification or expands a collapsed notification stack.")
        }
        if draft == nil, let error {
          Text(error).font(.caption).foregroundStyle(.red)
        }
        if commands.isEmpty, draft == nil {
          Text("No commands").foregroundStyle(.secondary)
        }
        ForEach(commands) { command in
          if let draft, draft.commandID == command.id {
            editor(draft, title: command.name)
          } else {
            commandRow(
              command,
              hasUniqueID: !command.id.isEmpty && commandsByID[command.id]?.count == 1,
              revision: revision, canReorder: canReorder,
            )
          }
        }
        if let draft, !commands.contains(where: { $0.id == draft.commandID }) {
          editor(draft, title: draft.title)
        }
      }
      .task { refreshInputSources() }
      .onReceive(DistributedNotificationCenter.default().publisher(for: .init(kTISNotifyEnabledKeyboardInputSourcesChanged as String))) { _ in
        refreshInputSources()
      }
      .alert("Remove Command?", isPresented: Binding(
        get: { removal != nil },
        set: { if !$0 { removal = nil } },
      ), presenting: removal) { removal in
        Button("Cancel", role: .cancel) {}
          .keyboardShortcut(.defaultAction)
        Button("Remove Command", role: .destructive) { remove(removal) }
      } message: { removal in
        Text("“\(removal.name)” will be removed from this workflow.")
      }
    }

    private func commandRow(
      _ command: ConfigurationDocument.CommandRow, hasUniqueID: Bool,
      revision: EditorConfiguration.RenameDraft?, canReorder: Bool,
    ) -> some View {
      VStack(alignment: .leading) {
        HStack(alignment: .top) {
          VStack(alignment: .leading, spacing: 2) {
            Text(command.name).font(.subheadline.weight(.medium))
            if !command.isEffectivelyEnabled {
              Text("Disabled").font(.caption).foregroundStyle(.secondary)
            }
          }
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)

          if let revision, hasUniqueID {
            HStack {
              editButton(command)
              Menu {
                Button(command.isEffectivelyEnabled ? "Disable" : "Enable") {
                  setEnabled(!command.isEffectivelyEnabled, commandID: command.id, revision: revision)
                }
                if canReorder {
                  moveButton(.up, command: command, revision: revision, atBoundary: command.id == commands.first?.id)
                  moveButton(.down, command: command, revision: revision, atBoundary: command.id == commands.last?.id)
                }
                Divider()
                Button("Remove…", role: .destructive) {
                  guard let revision = configuration.renameDraft() else { return }

                  removal = Removal(revision: revision, commandID: command.id, name: command.name)
                }
              } label: {
                Label("Command Actions", systemImage: "ellipsis")
                  .labelStyle(.iconOnly)
              }
              .accessibilityLabel("Actions for \(command.name)")
              .help("Command Actions")
              .disabled(draft != nil || isSaving)
            }
            .fixedSize()
          }
        }
        commandDetails(command)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .surface(brand.card)
    }

    private func moveButton(
      _ direction: ConfigurationFile.CommandMoveDirection, command: ConfigurationDocument.CommandRow,
      revision: EditorConfiguration.RenameDraft, atBoundary: Bool,
    ) -> some View {
      Button(direction == .up ? "Move Up" : "Move Down") {
        move(command.id, direction: direction, revision: revision)
      }
      .disabled(atBoundary)
    }

    @ViewBuilder
    private func editButton(_ row: ConfigurationDocument.CommandRow) -> some View {
      switch row.content {
      case .windowFocus:
        if let command = row.editableWindowFocus {
          editButton(for: row) { edit(command.kind, commandID: row.id) }
        }
      case .windowTiling:
        if let command = row.editableWindowTiling {
          editButton(for: row) { editTiling(command.kind, commandID: row.id) }
        }
      case .windowTidy:
        if let command = row.editableWindowTidy {
          editButton(for: row) { editWindowTidy(command.rules, commandID: row.id) }
        }
      case .windowManagement:
        if let command = row.editableWindowManagement {
          editButton(for: row) { editWindowManagement(command.kind, commandID: row.id) }
        }
      case let .text(command) where row.kind == nil || row.kind == "textCommand":
        if case let .insertText(insertion) = command.kind {
          editButton(for: row) { editText(insertion.input, commandID: row.id) }
        }
      case let .inputSource(command):
        editButton(for: row) { editInputSource(command.inputSourceID, commandID: row.id) }
      case .open:
        if let command = row.editableOpenCommand {
          editButton(for: row) { editAppTarget(.open, application: command.application, commandID: row.id, path: command.path) }
        }
      case .application:
        if let command = row.editableOpenAppCommand {
          editButton(for: row) { editAppTarget(.openApp, application: command.application, commandID: row.id) }
        }
      case let .runWorkflow(command) where row.kind == nil || row.kind == "runWorkflow":
        editButton(for: row) { editWorkflowCall(command.workflowID, commandID: row.id) }
      case .keyboardSequence:
        if let command = row.editableKeyboardSequence {
          editButton(for: row) { editSentKeystrokes(command, commandID: row.id) }
        }
      case .menuBar:
        if let path = row.editableMenuBarPath {
          editButton(for: row) {
            editMenuBar(commandID: row.id, names: path.names, application: path.command.application)
          }
        }
      case .mouse:
        if let command = row.editableMouseClick, case let .click(.focused(anchor)) = command.kind {
          editButton(for: row) { editMouseClick(anchor, commandID: row.id) }
        }
      case .uiElement where commands.count == 1:
        if let command = row.editableUIElementButton {
          editButton(for: row) { editUIElementButton(command, commandID: row.id) }
        }
      case .shortcut:
        if let command = row.editableRunShortcut {
          editButton(for: row) { editRunShortcut(command, commandID: row.id) }
        }
      default:
        EmptyView()
      }
    }

    private func editButton(for row: ConfigurationDocument.CommandRow, action: @escaping () -> Void) -> some View {
      Button("Edit…", action: action)
        .accessibilityLabel("Edit \(row.name)")
        .disabled(draft != nil || isSaving)
    }

    @ViewBuilder
    private func commandDetails(_ command: ConfigurationDocument.CommandRow) -> some View {
      switch command.content {
      case let .windowFocus(value):
        commandDetails(value)
        if command.editableWindowFocus == nil {
          Text("Read-only in Editor")
        }
      case let .windowTiling(value): commandDetails(value)
      case let .windowManagement(value):
        commandDetails(value)
        if command.editableWindowManagement == nil {
          Text("Read-only in Editor")
        }
      case let .windowTidy(value):
        commandDetails(value)
        if command.editableWindowTidy == nil {
          Text("Read-only in Editor")
        }
      case let .windowSystem(value): commandDetails(value)
      case .dismissNotification: dismissNotificationDetails()
      case let .inputSource(value): commandDetails(value, inputSources: inputSources)
      case let .open(value): commandDetails(value)
      case let .application(value): commandDetails(value)
      case let .appFocus(value): commandDetails(value)
      case let .text(value): commandDetails(value)
      case let .shortcut(value): commandDetails(value)
      case let .script(value): commandDetails(value)
      case let .mouse(value):
        commandDetails(value)
        if command.editableMouseClick == nil {
          Text("Read-only in Editor")
        }
      case let .menuBar(value): commandDetails(value)
      case .activateLastApplication: activateLastApplicationDetails()
      case .repeatLastWorkflow: repeatLastWorkflowDetails()
      case let .runWorkflow(value): commandDetails(value)
      case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace:
        legacyWorkspaceDetails()
      case let .uiElement(value):
        commandDetails(value)
        if commands.count != 1 || command.editableUIElementButton == nil {
          Text("Read-only in Editor")
        }
      case let .keyboardSequence(value): commandDetails(value)
      case .unsupported:
        Text("Unsupported command: \(command.kind ?? "Unknown")")
      case let .invalid(message):
        Text(message)
      }
    }

    private func editor(_ draft: Draft, title: String) -> some View {
      VStack {
        Text(title).font(.subheadline.weight(.medium))
        switch draft.kind {
        case .windowFocus: WindowFocusFields(kind: $kind)
        case .windowTiling: WindowTilingFields(kind: $tiling)
        case .windowTidy: WindowTidyFields(items: $tidyRules)
        case .windowManagement: WindowManagementFields(kind: $windowManagementKind)
        case .text: TextCommandFields(text: $input)
        case .inputSource: inputSourceFields(selection: $inputSourceID, inputSources: inputSources)
        case .open:
          TextField("URL or File Path", text: $input)
          AppTargetPicker(application: $application, mode: .openWith)
        case .openApp:
          AppTargetPicker(application: $application, mode: .required)
          if draft.commandID == nil {
            OpenAppOptions(modifiers: $openAppModifiers)
          }
        case let .workflowCall(targets):
          Picker("Target Workflow", selection: $workflowID) {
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
          Text("Manual Only").font(.caption).foregroundStyle(.secondary)
        case .sentKeystrokes:
          SentKeystrokeFields(strokes: $sentKeystrokes)
        case .menuBar:
          AppTargetPicker(application: $application, mode: .frontmost)
          MenuBarPathFields(items: $menuPath)
        case .mouseClick:
          MouseClickFields(anchor: $mouseAnchor)
        case .uiElementButton:
          UIElementButtonFields(property: $buttonProperty, value: $input)
        case let .runShortcut(savedIdentifier):
          RunShortcutFields(identifier: $input, variableName: $shortcutVariableName, savedIdentifier: savedIdentifier)
        case .repeatLastWorkflow:
          repeatLastWorkflowDetails()
            .font(.caption)
            .foregroundStyle(.secondary)
        case .activateLastApplication:
          activateLastApplicationDetails()
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if let error {
          Text(error).font(.caption).foregroundStyle(.red)
        }
        HStack {
          Spacer()
          Button("Cancel", role: .cancel) {
            self.draft = nil
            error = nil
          }
          Button("Save") { save(draft) }
            .disabled(!canSave(draft.kind))
        }
      }
      .disabled(isSaving)
      .frame(maxWidth: .infinity, alignment: .leading)
      .surface(brand.card)
    }

    private func canSave(_ kind: Draft.Kind) -> Bool {
      switch kind {
      case .windowFocus, .windowTiling, .windowManagement, .repeatLastWorkflow, .activateLastApplication, .mouseClick: true
      case .windowTidy: tidyRules.allSatisfy(\.rule.isValid)
      case .text, .open: !input.isEmpty
      case .openApp: application != nil
      case .inputSource: inputSources.contains { $0.id == inputSourceID }
      case let .workflowCall(targets): targets.contains { $0.id == workflowID }
      case .sentKeystrokes: SentKeystrokeFields.validKeys(in: sentKeystrokes) != nil
      case .menuBar: !menuPath.isEmpty && menuPath.allSatisfy { Command.MenuBar.isValidMenuItemName($0.name) }
      case .uiElementButton: Command.UIElement.isValidMatchValue(input)
      case .runShortcut: !input.isEmpty
      }
    }

    private func edit(_ kind: Command.WindowFocus.Kind, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      self.kind = kind
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .windowFocus)
    }

    private func editText(_ input: String = "", commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      self.input = input
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .text)
    }

    private func editTiling(_ kind: Command.WindowTiling.Kind, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      tiling = kind
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .windowTiling)
    }

    private func editWindowTidy(_ rules: [Command.WindowTidy.Rule] = [], commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      tidyRules = rules.map { .init(rule: $0) }
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .windowTidy)
    }

    private func editWindowManagement(_ kind: Command.WindowManagement.Kind, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      windowManagementKind = kind
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .windowManagement)
    }

    private func refreshInputSources() {
      inputSources = InputSource.Controller().availableInputSources()
    }

    private func editInputSource(_ id: String = "", commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      inputSourceID = id
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .inputSource)
    }

    private func editAppTarget(
      _ kind: Draft.Kind, application: ApplicationCatalog.Application?, commandID: String?, path: String = "",
    ) {
      guard let revision = configuration.renameDraft() else { return }

      input = path
      self.application = application
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: kind)
    }

    private func newOpenApp() {
      guard let revision = configuration.renameDraft() else { return }

      application = nil
      openAppModifiers = []
      error = nil
      draft = Draft(revision: revision, commandID: nil, kind: .openApp)
    }

    private func newActivateLastApplication() {
      guard let revision = configuration.renameDraft() else { return }

      error = nil
      draft = Draft(revision: revision, commandID: nil, kind: .activateLastApplication)
    }

    private func editWorkflowCall(_ savedWorkflowID: String = "", commandID: String? = nil) {
      guard let revision = configuration.renameDraft(), let file = revision.snapshot.file else { return }

      workflowID = savedWorkflowID
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .workflowCall(
        file.workflowCallTargets(excluding: revision.address.workflowID),
      ))
    }

    private func editSentKeystrokes(_ command: Command.KeyboardSequence? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      sentKeystrokes = command?.keys.map { .init(keyCode: $0.keyCode, modifiers: $0.modifiers) } ?? [.init()]
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .sentKeystrokes)
    }

    private func newRepeatLastWorkflow() {
      guard let revision = configuration.renameDraft(), let file = revision.snapshot.file else { return }

      do {
        try file.checkRepeatLastWorkflowEligibility(at: revision.address)
        error = nil
        draft = Draft(revision: revision, commandID: nil, kind: .repeatLastWorkflow)
      } catch {
        self.error = error.localizedDescription
      }
    }

    private func editMenuBar(
      commandID: String? = nil, names: [String] = [""], application: ApplicationCatalog.Application? = nil,
    ) {
      guard let revision = configuration.renameDraft() else { return }

      menuPath = names.map { MenuBarPathFields.Item(name: $0) }
      self.application = application
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .menuBar)
    }

    private func editRunShortcut(_ command: Command.Shortcut? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      let savedIdentifier = command?.shortcutIdentifier ?? ""
      input = savedIdentifier
      shortcutVariableName = command?.variableName ?? ""
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .runShortcut(savedIdentifier: savedIdentifier))
    }

    private func editMouseClick(_ anchor: Command.Mouse.Anchor = .center, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      mouseAnchor = anchor
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .mouseClick)
    }

    private func editUIElementButton(_ command: Command.UIElement? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      buttonProperty = command?.property ?? .title
      input = command?.value ?? ""
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .uiElementButton)
    }

    private func save(_ draft: Draft) {
      isSaving = true
      error = nil
      let kind = kind
      let tiling = tiling
      let tidyRules = tidyRules.map(\.rule)
      let windowManagementKind = windowManagementKind
      let input = input
      let inputSourceID = inputSourceID
      let application = application
      let openAppModifiers = openAppModifiers
      let workflowID = workflowID
      let sentKeystrokes = sentKeystrokes
      let menuNames = menuPath.map(\.name)
      let mouseAnchor = mouseAnchor
      let buttonProperty = buttonProperty
      let shortcutVariableName = shortcutVariableName
      Task {
        defer { isSaving = false }
        do {
          switch draft.kind {
          case .windowFocus:
            try await configuration.saveWindowFocus(draft.revision, commandID: draft.commandID, kind: kind)
          case .windowTiling:
            try await configuration.saveWindowTiling(draft.revision, commandID: draft.commandID, kind: tiling)
          case .windowTidy:
            try await configuration.saveWindowTidy(draft.revision, commandID: draft.commandID, rules: tidyRules)
          case .windowManagement:
            try await configuration.saveWindowManagement(draft.revision, commandID: draft.commandID, kind: windowManagementKind)
          case .text:
            try await configuration.saveCommandText(draft.revision, commandID: draft.commandID, input: input)
          case .inputSource:
            try await configuration.saveInputSource(draft.revision, commandID: draft.commandID, inputSourceID: inputSourceID)
          case .open:
            try await configuration.saveOpenCommand(
              draft.revision, commandID: draft.commandID, path: input, application: application,
            )
          case .openApp:
            guard let application else { throw ConfigurationWriter.SaveError.invalidOpenApplication }

            if let commandID = draft.commandID {
              try await configuration.saveOpenAppTarget(draft.revision, commandID: commandID, application: application)
            } else {
              try await configuration.addOpenApp(draft.revision, application: application, modifiers: openAppModifiers)
            }
          case .workflowCall:
            try await configuration.saveWorkflowCall(draft.revision, commandID: draft.commandID, workflowID: workflowID)
          case .sentKeystrokes:
            guard let keys = SentKeystrokeFields.validKeys(in: sentKeystrokes) else {
              throw ConfigurationWriter.SaveError.invalidSentKeystrokes
            }

            try await configuration.saveSentKeystrokes(draft.revision, commandID: draft.commandID, keys: keys)
          case .menuBar:
            try await configuration.saveMenuBar(
              draft.revision, commandID: draft.commandID, names: menuNames, application: application,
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
          }
          self.draft = nil
        } catch {
          self.error = error.localizedDescription
        }
      }
    }

    private func remove(_ removal: Removal) {
      isSaving = true
      error = nil
      Task {
        defer { isSaving = false }
        do {
          try await configuration.removeCommand(removal.revision, commandID: removal.commandID)
        } catch {
          self.error = error.localizedDescription
        }
      }
    }

    private func addDismissNotification(_ revision: EditorConfiguration.RenameDraft) {
      isSaving = true
      Task {
        defer { isSaving = false }
        do {
          try await configuration.addDismissNotification(revision)
        } catch {
          self.error = error.localizedDescription
        }
      }
    }

    private func setEnabled(_ isEnabled: Bool, commandID: String, revision: EditorConfiguration.RenameDraft) {
      isSaving = true
      error = nil
      Task {
        defer { isSaving = false }
        do {
          try await configuration.saveCommandEnabled(revision, commandID: commandID, isEnabled: isEnabled)
        } catch {
          self.error = error.localizedDescription
        }
      }
    }

    private func move(
      _ commandID: String, direction: ConfigurationFile.CommandMoveDirection, revision: EditorConfiguration.RenameDraft,
    ) {
      isSaving = true
      error = nil
      Task {
        defer { isSaving = false }
        do {
          try await configuration.moveCommand(revision, commandID: commandID, direction: direction)
        } catch {
          self.error = error.localizedDescription
        }
      }
    }
  }
}
