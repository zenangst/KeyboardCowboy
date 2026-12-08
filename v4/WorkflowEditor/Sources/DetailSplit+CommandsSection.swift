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
        case sentKeystrokes, windowTiling, windowManagement, menuBar
        case runShortcut(savedIdentifier: String)
      }

      let revision: EditorConfiguration.RenameDraft
      let commandID: String?
      let kind: Kind

      var title: String {
        switch kind {
        case .windowFocus: commandID == nil ? "New Window Command" : "Edit Window Command"
        case .windowTiling: commandID == nil ? "New Window Tiling Command" : "Edit Window Tiling Command"
        case .windowManagement: commandID == nil ? "New Window Management Command" : "Edit Window Management Command"
        case .text: commandID == nil ? "New Text Command" : "Edit Text Command"
        case .inputSource: commandID == nil ? "New Input Source Command" : "Edit Input Source Command"
        case .open: "Edit Open Command"
        case .openApp: "Edit Open App"
        case .workflowCall: "Edit Run Workflow"
        case .sentKeystrokes: "Edit Sent Keystrokes"
        case .menuBar: commandID == nil ? "New Menu Bar Command" : "Edit Menu Bar Command"
        case .runShortcut: commandID == nil ? "New Run Shortcut" : "Edit Run Shortcut"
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
    @State private var kind: Command.WindowFocus.Kind = .moveFocusToNextWindowGlobal
    @State private var tiling: Command.WindowTiling.Kind = .left
    @State private var windowManagementKind: Command.WindowManagement.Kind = .center
    @State private var input = ""
    @State private var application: ApplicationCatalog.Application?
    @State private var workflowID = ""
    @State private var inputSourceID = ""
    @State private var inputSources: [InputSource] = []
    @State private var isSaving = false
    @State private var error: String?
    @State private var sentKeystrokes: [SentKeystrokeFields.Stroke] = []
    @State private var menuPath: [MenuBarPathFields.Item] = []
    @State private var shortcutVariableName = ""

    let commands: [ConfigurationDocument.CommandRow]

    var body: some View {
      let commandsByID = Dictionary(grouping: commands, by: \.id)
      let moveRevision = configuration.renameDraft().flatMap { revision in
        revision.snapshot.file?.canReorderCommands(at: revision.address) == true ? revision : nil
      }
      VStack {
        HStack {
          Text("Commands").font(.headline)
          Spacer()
          if configuration.canRenameWorkflow {
            Menu {
              Menu("Window") {
                Button("Next Window") { edit(.moveFocusToNextWindowGlobal) }
                Button("Previous Window") { edit(.moveFocusToPreviousWindowGlobal) }
              }
              Button("Window Tiling") { editTiling(.left) }
              Button("Window Management") { editWindowManagement(.center) }
              Button("Insert Text") { editText() }
              Button("Change Input Source") { editInputSource() }
              Button("Menu Bar") { editMenuBar() }
              Button("Run Shortcut") { editRunShortcut() }
            } label: {
              Label("New Command", systemImage: "plus")
            }
            .disabled(draft != nil || isSaving)
          }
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
              moveRevision: moveRevision,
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
      _ command: ConfigurationDocument.CommandRow, hasUniqueID: Bool, moveRevision: EditorConfiguration.RenameDraft?,
    ) -> some View {
      VStack(alignment: .leading) {
        HStack(alignment: .top) {
          VStack(alignment: .leading, spacing: 2) {
            Text(command.name).font(.subheadline.weight(.medium))
            if command.isEnabled == false {
              Text("Disabled").font(.caption).foregroundStyle(.secondary)
            }
          }
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)

          if configuration.canRenameWorkflow, hasUniqueID {
            HStack {
              editButton(command)
              Menu {
                if let moveRevision {
                  moveButton(.up, command: command, revision: moveRevision, atBoundary: command.id == commands.first?.id)
                  moveButton(.down, command: command, revision: moveRevision, atBoundary: command.id == commands.last?.id)
                  Divider()
                }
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
      case let .windowFocus(focus) where focus.kind.cycleAction == .nextInSpace || focus.kind.cycleAction == .previousInSpace:
        editButton(for: row) { edit(focus.kind, commandID: row.id) }
      case .windowTiling:
        if let command = row.editableWindowTiling {
          editButton(for: row) { editTiling(command.kind, commandID: row.id) }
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
        editButton(for: row) { editWorkflowCall(command, commandID: row.id) }
      case .keyboardSequence:
        if let command = row.editableKeyboardSequence {
          editButton(for: row) {
            guard let revision = configuration.renameDraft() else { return }

            sentKeystrokes = command.keys.map { .init(keyCode: $0.keyCode, modifiers: $0.modifiers) }
            error = nil
            draft = Draft(revision: revision, commandID: row.id, kind: .sentKeystrokes)
          }
        }
      case .menuBar:
        if let path = row.editableMenuBarPath {
          editButton(for: row) {
            editMenuBar(commandID: row.id, names: path.names, application: path.command.application)
          }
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
      case let .windowFocus(value): commandDetails(value)
      case let .windowTiling(value): commandDetails(value)
      case let .windowManagement(value):
        commandDetails(value)
        if command.editableWindowManagement == nil {
          Text("Read-only in Editor")
        }
      case let .windowTidy(value): commandDetails(value)
      case let .windowSystem(value): commandDetails(value)
      case .dismissNotification: dismissNotificationDetails()
      case let .inputSource(value): commandDetails(value, inputSources: inputSources)
      case let .open(value): commandDetails(value)
      case let .application(value): commandDetails(value)
      case let .appFocus(value): commandDetails(value)
      case let .text(value): commandDetails(value)
      case let .shortcut(value): commandDetails(value)
      case let .script(value): commandDetails(value)
      case let .mouse(value): commandDetails(value)
      case let .menuBar(value): commandDetails(value)
      case .activateLastApplication: activateLastApplicationDetails()
      case .repeatLastWorkflow: repeatLastWorkflowDetails()
      case let .runWorkflow(value): commandDetails(value)
      case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace:
        legacyWorkspaceDetails()
      case let .uiElement(value): commandDetails(value)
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
        case .windowManagement: WindowManagementFields(kind: $windowManagementKind)
        case .text: TextCommandFields(text: $input)
        case .inputSource: inputSourceFields(selection: $inputSourceID, inputSources: inputSources)
        case .open:
          TextField("URL or File Path", text: $input)
          AppTargetPicker(application: $application, mode: .openWith)
        case .openApp:
          AppTargetPicker(application: $application, mode: .required)
        case let .workflowCall(targets):
          Picker("Target Workflow", selection: $workflowID) {
            if !targets.contains(where: { $0.id == workflowID }) {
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
        case let .runShortcut(savedIdentifier):
          RunShortcutFields(identifier: $input, variableName: $shortcutVariableName, savedIdentifier: savedIdentifier)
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
      case .windowFocus, .windowTiling, .windowManagement: true
      case .text, .open: !input.isEmpty
      case .openApp: application != nil
      case .inputSource: inputSources.contains { $0.id == inputSourceID }
      case let .workflowCall(targets): targets.contains { $0.id == workflowID }
      case .sentKeystrokes: SentKeystrokeFields.validKeys(in: sentKeystrokes) != nil
      case .menuBar: !menuPath.isEmpty && menuPath.allSatisfy { Command.MenuBar.isValidMenuItemName($0.name) }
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
      _ kind: Draft.Kind, application: ApplicationCatalog.Application?, commandID: String, path: String = "",
    ) {
      guard let revision = configuration.renameDraft() else { return }

      input = path
      self.application = application
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: kind)
    }

    private func editWorkflowCall(_ command: Command.WorkflowCall, commandID: String) {
      guard let revision = configuration.renameDraft(), let file = revision.snapshot.file else { return }

      workflowID = command.workflowID
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .workflowCall(
        file.workflowCallTargets(excluding: revision.address.workflowID),
      ))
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

    private func save(_ draft: Draft) {
      isSaving = true
      error = nil
      let kind = kind
      let tiling = tiling
      let windowManagementKind = windowManagementKind
      let input = input
      let inputSourceID = inputSourceID
      let application = application
      let workflowID = workflowID
      let menuNames = menuPath.map(\.name)
      let shortcutVariableName = shortcutVariableName
      Task {
        defer { isSaving = false }
        do {
          switch draft.kind {
          case .windowFocus:
            try await configuration.saveWindowFocus(draft.revision, commandID: draft.commandID, kind: kind)
          case .windowTiling:
            try await configuration.saveWindowTiling(draft.revision, commandID: draft.commandID, kind: tiling)
          case .windowManagement:
            try await configuration.saveWindowManagement(draft.revision, commandID: draft.commandID, kind: windowManagementKind)
          case .text:
            try await configuration.saveCommandText(draft.revision, commandID: draft.commandID, input: input)
          case .inputSource:
            try await configuration.saveInputSource(draft.revision, commandID: draft.commandID, inputSourceID: inputSourceID)
          case .open:
            guard let commandID = draft.commandID else { throw ConfigurationWriter.SaveError.unsupportedOpenCommand }

            try await configuration.saveOpenCommand(
              draft.revision, commandID: commandID, path: input, application: application,
            )
          case .openApp:
            guard let commandID = draft.commandID, let application else {
              throw ConfigurationWriter.SaveError.unsupportedOpenAppCommand
            }

            try await configuration.saveOpenAppTarget(draft.revision, commandID: commandID, application: application)
          case .workflowCall:
            guard let commandID = draft.commandID else { return }

            try await configuration.saveWorkflowCall(draft.revision, commandID: commandID, workflowID: workflowID)
          case .sentKeystrokes:
            guard let commandID = draft.commandID,
                  let keys = SentKeystrokeFields.validKeys(in: sentKeystrokes)
            else { throw ConfigurationWriter.SaveError.invalidSentKeystrokes }

            try await configuration.saveSentKeystrokes(draft.revision, commandID: commandID, keys: keys)
          case .menuBar:
            try await configuration.saveMenuBar(
              draft.revision, commandID: draft.commandID, names: menuNames, application: application,
            )
          case .runShortcut:
            try await configuration.saveRunShortcut(
              draft.revision, commandID: draft.commandID, shortcutIdentifier: input, variableName: shortcutVariableName,
            )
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
