import ApplicationCatalog
import Bonzai
import Carbon
import Commands
import Configuration
import InputSourceSystem
import SwiftUI

extension DetailSplit {
  struct CommandsSection: View {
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
      action: ConfigurationFile.NotificationAction,
    )?
    @State private var values = Values()
    @State private var isSaving = false
    @State private var isReviewing = false
    @State private var requiresReview = false
    @State private var error: String?

    let commands: [ConfigurationDocument.CommandRow]

    private var editing: Editing {
      Editing(configuration: configuration, commands: commands, values: $values, draft: $draft, error: $error)
    }

    static func hasStandaloneButton(_ commands: [ConfigurationDocument.CommandRow]) -> Bool {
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
      let canAddCommand = configuration.canRenameWorkflow && !Self.hasStandaloneButton(commands)
      VStack {
        HStack {
          Text("Commands")
            .font(.headline)
            .focusable(!canAddCommand)
            .focused($keyboardFocus, equals: .heading)
          Spacer()
          if configuration.canRenameWorkflow {
            Menu {
              newCommands(editing) { action in
                notificationDraft = configuration.renameDraft().map { ($0, action) }
                error = nil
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
      .task { editing.refreshInputSources() }
      .onReceive(
        DistributedNotificationCenter.default()
          .publisher(for: .init(kTISNotifyEnabledKeyboardInputSourcesChanged as String)),
      ) { _ in
        editing.refreshInputSources()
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
  }
}

extension DetailSplit.CommandsSection {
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
          rowActions(command, revision: revision, canReorder: canReorder)
        }
      }
      commandDetails(command, inputSources: values.inputSources)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .surface(brand.card)
  }

  private func rowActions(
    _ command: ConfigurationDocument.CommandRow, revision: EditorConfiguration.RenameDraft, canReorder: Bool,
  ) -> some View {
    HStack {
      if let action = editing.editAction(command) {
        editButton(for: command, action: action)
      }
      if canReview(command) {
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

  private func moveButton(
    _ direction: ConfigurationFile.CommandMoveDirection, command: ConfigurationDocument.CommandRow,
    revision: EditorConfiguration.RenameDraft, atBoundary: Bool,
  ) -> some View {
    Button(direction == .up ? "Move Up" : "Move Down") {
      move(command.id, direction: direction, revision: revision)
    }
    .disabled(atBoundary)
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
      commandFields(draft, form: $values, focus: $keyboardFocus)
      if let error {
        Text(error).font(.caption).foregroundStyle(.red)
      }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { closeEditor(draft) }
          .focused($keyboardFocus, equals: .cancel)
        Button("Save") { save(draft) }
          .disabled(isStale || !values.canSave(draft.kind))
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
      case .inputSource where values.inputSources.isEmpty: .cancel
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
      returnFocus = editing.editAction(row) == nil ? .actions(row.id) : .edit(row.id)
    } else {
      returnFocus = configuration.canRenameWorkflow && !Self
        .hasStandaloneButton(currentCommands) ? .newCommand : .heading
    }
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
          commandID: draft.commandID,
        )
        let reviewedKind = try draft.reviewedKind(revision, workflow: workflow)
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
    let snapshot = values
    Task {
      defer { isSaving = false }
      do {
        try await snapshot.save(draft, configuration: configuration)
        closeEditor(draft)
      } catch ConfigurationWriter.SaveError.conflict {
        requiresReview = true
      } catch {
        self.error = error.localizedDescription
      }
    }
  }

  private func update(_ operation: @escaping @MainActor () async throws -> Void) {
    isSaving = true
    error = nil
    Task {
      defer { isSaving = false }
      do { try await operation() } catch { self.error = error.localizedDescription }
    }
  }

  private func remove(_ removal: Removal) {
    update { try await configuration.removeCommand(removal.revision, commandID: removal.commandID) }
  }

  private func addNotification(
    _ revision: EditorConfiguration.RenameDraft,
    action: ConfigurationFile.NotificationAction,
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
    update { try await configuration.saveCommandEnabled(revision, commandID: commandID, isEnabled: isEnabled) }
  }

  private func restoreShell(_ source: String, commandID: String, revision: EditorConfiguration.RenameDraft) {
    update {
      try await configuration.saveRevision(revision.snapshot, while: { configuration.matches(revision) }, update: {
        try $0.setLiteralInlineShellSource(source, commandID: commandID, at: revision.address)
      })
    }
  }

  private func move(
    _ commandID: String, direction: ConfigurationFile.CommandMoveDirection, revision: EditorConfiguration.RenameDraft,
  ) {
    update { try await configuration.moveCommand(revision, commandID: commandID, direction: direction) }
  }
}
