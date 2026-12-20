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
        case windowFocus, text, inputSource, workflowCall([ConfigurationFile.WorkflowCallTarget])
        case open(savedReuse: Bool)
        case application(Command.Application.Action)
        case sentKeystrokes, windowTiling, windowTidy, windowManagement, menuBar
        case mouseClick, uiElementButton
        case windowSystem, appFocus, inlineAppleScript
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
        case .workflowCall: commandID == nil ? "New Run Workflow" : "Edit Run Workflow"
        case .sentKeystrokes: commandID == nil ? "New Play Keyboard Shortcuts Command" : "Edit Play Keyboard Shortcuts"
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

    private enum RowID: Hashable {
      case saved(String)
      case ambiguous(Int)
    }

    enum FocusTarget: Hashable {
      case editor, cancel, newCommand, heading
      case edit(String), actions(String)
    }

    @Environment(EditorConfiguration.self) private var configuration
    @Environment(\.brand) private var brand
    @State private var draft: Draft?
    @State private var returnFocus: FocusTarget?
    @FocusState private var keyboardFocus: FocusTarget?
    @State private var removal: Removal?
    @State private var notificationDraft: (
      revision: EditorConfiguration.RenameDraft,
      action: ConfigurationFile.NotificationAction
    )?
    @State private var kind: Command.WindowFocus.Kind = .moveFocusToNextWindowGlobal
    @State private var tiling: Command.WindowTiling.Kind = .left
    @State private var tidyRules: [WindowTidyFields.Item] = []
    @State private var windowManagement = WindowManagementFields.Draft(.center)
    @State private var windowSystemKind: Command.WindowSystem.Kind = .fillAllOpenWindows
    @State private var appFocus = AppFocusFields.Values()
    @State private var input = ""
    @State private var textMode: Command.Text.Insertion.Mode = .instant
    @State private var textInsertsReturn = false
    @State private var application: ApplicationCatalog.Application?
    @State private var reuseSafariTab = false
    @State private var openAppModifiers: Set<Command.Application.Modifier> = []
    @State private var workflowID = ""
    @State private var inputSourceID = ""
    @State private var inputSources: [InputSource] = []
    @State private var isSaving = false
    @State private var isReviewing = false
    @State private var requiresReview = false
    @State private var error: String?
    @State private var sentKeystrokes: [SentKeystrokeFields.Stroke] = []
    @State private var menuPath: [MenuBarPathFields.Item] = []
    @State private var mouseAnchor: Command.Mouse.Anchor = .center
    @State private var buttonProperty: Command.UIElement.Property = .title
    @State private var shortcutVariableName = ""

    let commands: [ConfigurationDocument.CommandRow]

    private func hasStandaloneButton(_ commands: [ConfigurationDocument.CommandRow]) -> Bool {
      guard commands.count == 1, let row = commands.first, row.isEnabled != false,
            case let .uiElement(command) = row.content
      else { return false }

      return command.meta.isEnabled && command.isValid
    }

    var body: some View {
      let commandsByID = Dictionary(grouping: commands, by: \.id)
      let rows = commands.enumerated().map { index, command in
        let unique = !command.id.isEmpty && commandsByID[command.id]?.count == 1
        return (id: unique ? RowID.saved(command.id) : .ambiguous(index), command: command, unique: unique)
      }
      let revision = configuration.renameDraft()
      let canReorder = revision.flatMap { $0.snapshot.file?.canReorderCommands(at: $0.address) } == true
      let matchesRevision = draft.map { configuration.matches($0.revision) }
      let isStale = requiresReview || matchesRevision == false
      let canAddCommand = configuration.canRenameWorkflow && !hasStandaloneButton(commands)
      VStack {
        HStack {
          Text("Commands")
            .font(.headline)
            .focusable(!canAddCommand)
            .focused($keyboardFocus, equals: .heading)
          Spacer()
          if configuration.canRenameWorkflow {
            Menu {
              Menu("Window") {
                Button("Next Window") { edit(.moveFocusToNextWindowGlobal) }
                Button("Previous Window") { edit(.moveFocusToPreviousWindowGlobal) }
                Button("Window Tiling") { editTiling(.left) }
                Button("Window Management") { editWindowManagement(.center) }
                Button("Tidy Windows") { editWindowTidy() }
                ForEach(Command.WindowSystem.Kind.allCases, id: \.self) { action in
                  Button(action.actionLabel) { editWindowSystem(action) }
                }
              }
              Menu("Input") {
                Button("Insert Text") { editText() }
                Button("Play Keyboard Shortcuts") { editSentKeystrokes() }
                Button("Change Input Source") { editInputSource() }
                Button("Mouse Click") { editMouseClick() }
              }
              Menu("Apps & System") {
                Button("Open") { editOpen() }
                Button("Open App") { editApplication(.open) }
                Button("Close App") { editApplication(.close) }
                Button("Hide App") { editApplication(.hide) }
                Button("Unhide App") { editApplication(.unhide) }
                Button("Activate Last Application") { newActivateLastApplication() }
                Button("Menu Bar") { editMenuBar() }
                let buttonTitle: LocalizedStringKey = commands.isEmpty
                  ? "UI Element Button" : "UI Element Button (Empty Workflow Only)"
                Button(buttonTitle) { editUIElementButton() }
                  .disabled(!commands.isEmpty)
                ForEach(ConfigurationFile.NotificationAction.allCases, id: \.self) { action in
                  Button("\(action.rawValue)…") {
                    notificationDraft = configuration.renameDraft().map { ($0, action) }
                    error = nil
                  }
                }
              }
              Menu("Workflow") {
                Button("Run Shortcut") { editRunShortcut() }
                Button("Inline AppleScript") { editInlineAppleScript() }
                Button("Run Workflow") { editWorkflowCall() }
                Button("Repeat Last Workflow") { newRepeatLastWorkflow() }
              }
            } label: {
              Label("New Command", systemImage: "plus")
            }
            .focused($keyboardFocus, equals: .newCommand)
            .disabled(draft != nil || isSaving || !canAddCommand)
          }
        }
        .alert("Add \(notificationDraft?.action.rawValue ?? "Notification")?", isPresented: Binding(
          get: { notificationDraft != nil },
          set: { if !$0 { notificationDraft = nil } },
        ), presenting: notificationDraft) { draft in
          Button("Cancel", role: .cancel) {}
          Button("Save") { addNotification(draft.revision, action: draft.action) }
        } message: { draft in
          switch draft.action {
          case .open: Text("Opens the first visible notification directly.")
          case .details: Text("Shows Options for the first visible notification, or opens it if there are no options.")
          case .dismiss: Text("Dismisses one notification or expands a collapsed notification stack.")
          }
        }
        if draft == nil, let error {
          Text(error).font(.caption).foregroundStyle(.red)
        }
        if commands.isEmpty, draft == nil {
          Text("No commands").foregroundStyle(.secondary)
        }
        if let draft, isStale {
          editor(draft, title: draft.title, isStale: true)
        }
        ForEach(rows, id: \.id) { row in
          if let draft, !isStale, row.unique, draft.commandID == row.command.id {
            editor(draft, title: row.command.name, isStale: false)
          } else {
            commandRow(row.command, hasUniqueID: row.unique, revision: revision, canReorder: canReorder)
          }
        }
        if let draft, !isStale, draft.commandID == nil {
          editor(draft, title: draft.title, isStale: false)
        }
      }
      .onChange(of: matchesRevision) { _, matches in
        if matches == false, let draft, !configuration.matches(draft.revision) {
          requiresReview = true
        }
      }
      .task(id: returnFocus) {
        guard let returnFocus else { return }

        // Wait for the card to replace the inline editor before moving focus.
        await Task.yield()
        guard !Task.isCancelled, draft == nil else { return }

        keyboardFocus = returnFocus
        self.returnFocus = nil
      }
      .task { refreshInputSources() }
      .onReceive(
        DistributedNotificationCenter.default()
          .publisher(for: .init(kTISNotifyEnabledKeyboardInputSourcesChanged as String))
      ) { _ in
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
            if command.hasConflictingIdentity {
              Text("Conflicting command IDs. This workflow cannot run until repaired.")
                .font(.caption)
            }
            if !command.isEffectivelyEnabled {
              Text("Disabled").font(.caption).foregroundStyle(.secondary)
            }
          }
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)

          if let revision, hasUniqueID, !command.hasConflictingIdentity {
            HStack {
              if let action = editAction(command) {
                editButton(for: command, action: action)
              }
              if let shortcut = command.editableRunShortcut, UUID(uuidString: shortcut.shortcutIdentifier) != nil,
                 command.legacyPayload != nil {
                ShellReviewButton(revision: revision, command: command)
                  .disabled(draft != nil || isSaving)
              } else if case let .script(script) = command.content,
                        (command.inlineShellRevision != nil && script.kind == .shellScript) || command
                          .originalInlineAppleScript != nil || command.reviewedAppleScriptFile != nil {
                ShellReviewButton(revision: revision, command: command)
                  .disabled(draft != nil || isSaving)
              }
              Menu {
                if case .unsupported = command.content, let shell = command.editableLiteralInlineShell {
                  Button("Restore Imported Shell Script") {
                    restoreShell(shell.source, commandID: command.id, revision: revision)
                  }
                }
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
                Label("Actions for \(command.name)", systemImage: "ellipsis")
                  .labelStyle(.iconOnly)
              }
              .accessibilityLabel("Actions for \(command.name)")
              .help("Actions for \(command.name)")
              .focused($keyboardFocus, equals: .actions(command.id))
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

    private func editAction(_ row: ConfigurationDocument.CommandRow) -> (() -> Void)? {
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
      case .windowSystem:
        guard let command = row.editableWindowSystem else { return nil }

        return { editWindowSystem(command.kind, commandID: row.id) }
      case let .text(command) where row.kind == nil || row.kind == "textCommand":
        guard case let .insertText(insertion) = command.kind else { return nil }

        return { editText(insertion, commandID: row.id) }
      case let .inputSource(command):
        return { editInputSource(command.inputSourceID, commandID: row.id) }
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
      case .appFocus:
        guard let command = row.editableAppFocus else { return nil }

        return { editAppFocus(command, commandID: row.id) }
      case .script:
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

    private func editButton(for row: ConfigurationDocument.CommandRow, action: @escaping () -> Void) -> some View {
      let address = configuration.workflowAddress
      return Button("Edit…") {
        guard configuration.workflowAddress == address, configuration.canStartCommandDraft(for: row) else { return }

        action()
      }
      .accessibilityLabel("Edit \(row.name)")
      .focused($keyboardFocus, equals: .edit(row.id))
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
      case let .windowSystem(value):
        commandDetails(value)
        if command.editableWindowSystem == nil {
          Text("Read-only in Editor")
        }
      case .navigation, .dock, .showNotificationCenter, .legacyUserMode:
        Text("Read-only in Editor")
      case .dismissNotification: dismissNotificationDetails()
      case .openNotification: Text("Opens the first visible notification directly.")
      case .openNotificationDetails: Text(
          "Shows Options for the first visible notification, or opens it if there are no options."
        )
      case let .inputSource(value): commandDetails(value, inputSources: inputSources)
      case let .open(value): commandDetails(value)
      case let .application(value): commandDetails(value)
      case let .appFocus(value):
        commandDetails(value)
        Text("Deprecated — this command no longer runs. Use Open App, Windows, or Spaces instead.")
        if command.editableAppFocus == nil {
          Text("Read-only in Editor")
        }
      case let .text(value): commandDetails(value)
      case let .shortcut(value): commandDetails(value)
      case let .script(value):
        commandDetails(value)
        if command.editableInlineAppleScript == nil {
          Text("Read-only in Editor")
        }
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

    private func editor(_ draft: Draft, title: String, isStale: Bool) -> some View {
      VStack {
        Text(title).font(.subheadline.weight(.medium))
        if isStale {
          Text("Stale command draft").font(.subheadline.weight(.medium))
          Text("The configuration changed on disk. Your draft has been kept.")
            .foregroundStyle(.secondary)
          if configuration.canRenameWorkflow, configuration.workflowAddress == draft.revision.address {
            Button("Reload Current Revision") { reload(draft) }
          } else {
            Text(configuration.reloadError ?? "This workflow is unavailable for editing in the current revision.")
              .foregroundStyle(.secondary)
          }
        }
        switch draft.kind {
        case .windowFocus: WindowFocusFields(kind: $kind, initialFocus: $keyboardFocus)
        case .windowTiling: WindowTilingFields(kind: $tiling, initialFocus: $keyboardFocus)
        case .windowTidy: WindowTidyFields(items: $tidyRules, initialFocus: $keyboardFocus)
        case .windowManagement: WindowManagementFields(draft: $windowManagement, initialFocus: $keyboardFocus)
        case .windowSystem: WindowSystemFields(kind: $windowSystemKind, initialFocus: $keyboardFocus)
        case .text:
          TextCommandFields(
            text: $input,
            mode: $textMode,
            insertsReturn: $textInsertsReturn,
            initialFocus: $keyboardFocus
          )
        case .inputSource: inputSourceFields(
            selection: $inputSourceID,
            inputSources: inputSources,
            initialFocus: $keyboardFocus
          )
        case .open:
          TextField("Destination", text: $input, prompt: Text("URL, file path, or $PASTEBOARD"))
            .focused($keyboardFocus, equals: .editor)
          Text("Use a URL or local path, or include a context variable or $name from an earlier command.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(Command.ContextVariable.allCases.map { "$" + $0.rawValue }.joined(separator: ", "))
          AppTargetPicker(application: $application, mode: .openWith)
          if Command.Open.canEditSafariTabReuse(path: input, application: application) {
            Toggle("Reuse Safari Tab", isOn: $reuseSafariTab)
          }
        case let .application(action):
          AppTargetPicker(
            application: $application, mode: action == .peek ? .keyboardPeek : .required, initialFocus: $keyboardFocus,
          )
          if action == .open || action == .peek {
            OpenAppOptions(modifiers: $openAppModifiers, action: action)
          }
          if action == .peek {
            Text("Uses the saved shortcut, which consumes its keystrokes. Changes require activation review.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        case .appFocus:
          AppFocusFields(values: $appFocus, initialFocus: $keyboardFocus)
        case .inlineAppleScript:
          InlineAppleScriptFields(source: $input, initialFocus: $keyboardFocus)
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
          .focused($keyboardFocus, equals: .editor)
          Text("Manual Only").font(.caption).foregroundStyle(.secondary)
        case .sentKeystrokes:
          SentKeystrokeFields(strokes: $sentKeystrokes, initialFocus: $keyboardFocus)
        case .menuBar:
          AppTargetPicker(application: $application, mode: .frontmost, initialFocus: $keyboardFocus)
          MenuBarPathFields(items: $menuPath)
        case .mouseClick:
          MouseClickFields(anchor: $mouseAnchor, initialFocus: $keyboardFocus)
        case .uiElementButton:
          UIElementButtonFields(property: $buttonProperty, value: $input, initialFocus: $keyboardFocus)
        case let .runShortcut(savedIdentifier):
          RunShortcutFields(
            identifier: $input, variableName: $shortcutVariableName, savedIdentifier: savedIdentifier,
            initialFocus: $keyboardFocus,
          )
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
          Button("Cancel", role: .cancel) { closeEditor(draft) }
            .focused($keyboardFocus, equals: .cancel)
          Button("Save") { save(draft) }
            .disabled(isStale || !canSave(draft.kind))
        }
      }
      .disabled(isSaving || isReviewing)
      .frame(maxWidth: .infinity, alignment: .leading)
      .surface(brand.card)
      .task {
        guard !isStale else { return }

        await Task.yield()
        guard !Task.isCancelled else { return }

        keyboardFocus = switch draft.kind {
        case .repeatLastWorkflow, .activateLastApplication: .cancel
        case .inputSource where inputSources.isEmpty: .cancel
        case let .workflowCall(targets) where targets.isEmpty: .cancel
        default: .editor
        }
      }
    }

    private func closeEditor(_ draft: Draft) {
      self.draft = nil
      requiresReview = false
      error = nil
      guard configuration.workflowAddress == draft.revision.address,
            let workflow = configuration.selectedWorkflow else { return }

      let currentCommands = workflow.commands
      let origin = currentCommands.filter { $0.id == draft.commandID }
      if configuration.canRenameWorkflow, origin.count == 1, let row = origin.first {
        returnFocus = editAction(row) == nil ? .actions(row.id) : .edit(row.id)
      } else {
        returnFocus = configuration.canRenameWorkflow && !hasStandaloneButton(currentCommands) ? .newCommand : .heading
      }
    }

    private func canSave(_ kind: Draft.Kind) -> Bool {
      switch kind {
      case .windowFocus, .windowTiling, .repeatLastWorkflow, .activateLastApplication, .mouseClick: true
      case .windowManagement: windowManagement.kind != nil
      case .windowSystem: true
      case .windowTidy: tidyRules.allSatisfy(\.rule.isValid)
      case .text, .open: !input.isEmpty
      case .application: application != nil
      case .appFocus: appFocus.bundleIdentifier != nil
      case .inlineAppleScript: ConfigurationFile.isValidInlineAppleScriptSource(input)
      case .inputSource: inputSources.contains { $0.id == inputSourceID }
      case let .workflowCall(targets): targets.contains { $0.id == workflowID }
      case .sentKeystrokes: SentKeystrokeFields.validKeys(in: sentKeystrokes) != nil
      case .menuBar: !menuPath.isEmpty && menuPath.allSatisfy(\.isValid)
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

    private func editText(_ insertion: Command.Text.Insertion? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      input = insertion?.input ?? ""
      textMode = insertion?.mode ?? .instant
      textInsertsReturn = insertion?.actions.contains(.insertEnter) == true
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

      windowManagement = .init(kind)
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .windowManagement)
    }

    private func editWindowSystem(_ kind: Command.WindowSystem.Kind, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      windowSystemKind = kind
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .windowSystem)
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

    private func editOpen(_ command: Command.Open? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      input = command?.path ?? ""
      application = command?.application
      reuseSafariTab = command?.reuseBrowserTab == true
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .open(savedReuse: reuseSafariTab))
    }

    private func editAppFocus(_ command: Command.AppFocus, commandID: String) {
      guard let revision = configuration.renameDraft() else { return }

      appFocus = .init(command)
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .appFocus)
    }

    private func editInlineAppleScript(_ source: String = "", commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      input = source
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .inlineAppleScript)
    }

    private func editApplication(
      _ action: Command.Application.Action, command: Command.Application? = nil, commandID: String? = nil,
    ) {
      guard let revision = configuration.renameDraft() else { return }

      application = command?.application
      openAppModifiers = command?.modifiers ?? []
      error = nil
      draft = Draft(revision: revision, commandID: commandID, kind: .application(action))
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

    private func editMenuBar(_ command: Command.MenuBar? = nil, commandID: String? = nil) {
      guard let revision = configuration.renameDraft() else { return }

      menuPath = (command?.tokens ?? [.menuItem(name: "")]).map(MenuBarPathFields.Item.init)
      application = command?.application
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

    private func reload(_ draft: Draft) {
      guard !isSaving, !isReviewing else { return }

      isReviewing = true
      error = nil
      Task {
        defer { isReviewing = false }
        do {
          let (revision, workflow) = try await configuration.reloadCommandDraft(
            draft.revision,
            commandID: draft.commandID
          )
          guard let file = revision.snapshot.file else { throw ConfigurationWriter.SaveError.unsupportedSource }

          if draft.commandID == nil, hasStandaloneButton(workflow.commands) {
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
            guard let commandID = draft.commandID,
                  file.editableKeyboardPeek(at: revision.address, commandID: commandID) != nil
            else {
              throw ConfigurationWriter.SaveError.unsupportedKeyboardPeek
            }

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
          self.draft = Draft(revision: revision, commandID: draft.commandID, kind: reviewedKind)
          requiresReview = false
        } catch {
          self.error = error.localizedDescription
        }
      }
    }

    private func save(_ draft: Draft) {
      guard !isSaving, !isReviewing, !requiresReview, configuration.matches(draft.revision) else { return }

      isSaving = true
      error = nil
      let kind = kind
      let tiling = tiling
      let tidyRules = tidyRules.map(\.rule)
      let windowManagementKind = windowManagement.kind
      let windowSystemKind = windowSystemKind
      let appFocus = appFocus
      let input = input
      let textMode = textMode
      let textActions: Set<Command.Text.Insertion.Action> = textInsertsReturn ? [.insertEnter] : []
      let inputSourceID = inputSourceID
      let application = application
      let reuseSafariTab = reuseSafariTab
      let openAppModifiers = openAppModifiers
      let workflowID = workflowID
      let sentKeystrokes = sentKeystrokes
      let menuTokens = menuPath.map(\.token)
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
            guard let windowManagementKind else { throw ConfigurationWriter.SaveError.unsupportedWindowManagement }

            try await configuration.saveWindowManagement(
              draft.revision,
              commandID: draft.commandID,
              kind: windowManagementKind
            )
          case .windowSystem:
            try await configuration.saveWindowSystem(draft.revision, commandID: draft.commandID, kind: windowSystemKind)
          case .text:
            try await configuration.saveCommandText(
              draft.revision, commandID: draft.commandID, input: input, mode: textMode, actions: textActions,
            )
          case .inputSource:
            try await configuration.saveInputSource(
              draft.revision,
              commandID: draft.commandID,
              inputSourceID: inputSourceID
            )
          case let .open(savedReuse):
            try await configuration.saveOpenCommand(
              draft.revision, commandID: draft.commandID, path: input, application: application,
              reuseBrowserTab: reuseSafariTab == savedReuse ? nil : reuseSafariTab,
            )
          case .application(.peek):
            guard let commandID = draft.commandID, let application else {
              throw ConfigurationWriter.SaveError.unsupportedKeyboardPeek
            }

            try await configuration.saveKeyboardPeek(
              draft.revision, commandID: commandID, application: application, modifiers: openAppModifiers,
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
              tiling: appFocus.tiling, createNewWindow: appFocus.createNewWindow, hideOtherApps: appFocus.hideOtherApps,
            )
          case .inlineAppleScript:
            try await configuration.saveInlineAppleScript(draft.revision, commandID: draft.commandID, source: input)
          case .workflowCall:
            try await configuration.saveWorkflowCall(draft.revision, commandID: draft.commandID, workflowID: workflowID)
          case .sentKeystrokes:
            guard let keys = SentKeystrokeFields.validKeys(in: sentKeystrokes) else {
              throw ConfigurationWriter.SaveError.invalidSentKeystrokes
            }

            try await configuration.saveSentKeystrokes(draft.revision, commandID: draft.commandID, keys: keys)
          case .menuBar:
            try await configuration.saveMenuBar(
              draft.revision, commandID: draft.commandID, tokens: menuTokens, application: application,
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
          closeEditor(draft)
        } catch ConfigurationWriter.SaveError.conflict {
          requiresReview = true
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

    private func addNotification(
      _ revision: EditorConfiguration.RenameDraft,
      action: ConfigurationFile.NotificationAction
    ) {
      isSaving = true
      Task {
        defer { isSaving = false }
        do {
          try await configuration.addNotification(revision, action: action)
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

    private func restoreShell(_ source: String, commandID: String, revision: EditorConfiguration.RenameDraft) {
      isSaving = true
      error = nil
      Task {
        defer { isSaving = false }
        do {
          try await configuration.saveRevision(revision.snapshot, while: { configuration.matches(revision) }) {
            try $0.setLiteralInlineShellSource(source, commandID: commandID, at: revision.address)
          }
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

typealias CommandEditorFocus = FocusState<DetailSplit.CommandsSection.FocusTarget?>.Binding

extension View {
  @ViewBuilder
  func commandEditorFocus(_ focus: CommandEditorFocus?, when isFirstControl: Bool = true) -> some View {
    if let focus, isFirstControl {
      focused(focus, equals: .editor)
    } else {
      self
    }
  }
}
