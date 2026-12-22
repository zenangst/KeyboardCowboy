import ApplicationCatalog
import Bonzai
import Carbon
import Commands
import Configuration
import InputSourceSystem
import SwiftUI

extension DetailSplit {
  @Injectable
  struct CommandsSection: View {
    struct Removal {
      let revision: EditorConfiguration.RenameDraft
      let commandID: String
      let name: String
    }

    enum FocusTarget: Hashable {
      case editor, cancel, newCommand, heading
      case edit(String), actions(String)
    }

    @Environment(EditorConfiguration.self) var configuration
    @Environment(\.brand) private var brand
    @State var draft: Draft?
    @State private var returnFocus: FocusTarget?
    @FocusState var keyboardFocus: FocusTarget?
    @State var removal: Removal?
    @State private var notificationDraft: (
      revision: EditorConfiguration.RenameDraft,
      action: ConfigurationFile.NotificationAction,
    )?
    @State private var values = Values()
    @State private var dragToken = UUID().uuidString
    @State var isSaving = false
    @State private var isReviewing = false
    @State private var requiresReview = false
    @State private var error: String?

    let commands: [ConfigurationDocument.CommandRow]

    var editing: Editing {
      Editing(configuration: configuration, commands: commands, values: $values, draft: $draft, error: $error)
    }

    var content: some View {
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
        ForEach(rows) { row in
          if let draft, !isStale, row.unique, draft.commandID == row.command.id {
            editor(draft, title: row.command.name, isStale: false)
          } else {
            commandRow(
              row.command, hasUniqueID: row.unique, revision: revision, canReorder: canReorder,
              offset: row.offset,
            )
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
    revision: EditorConfiguration.RenameDraft?, canReorder: Bool, offset: Int,
  ) -> some View {
    VStack(alignment: .leading) {
      HStack(alignment: .top) {
        CommandIcon(command: command)
          .frame(width: brand.commandIconSize, height: brand.commandIconSize)
        commandTitle(command)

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
    .contextMenu {
      if let revision, hasUniqueID, !command.hasConflictingIdentity, draft == nil, !isSaving {
        commandEdits(command, revision: revision, canReorder: canReorder)
      }
    }
    .draggable(canReorder && hasUniqueID && draft == nil && !isSaving ? "\(dragToken)|\(command.id)" : "")
    .background {
      GeometryReader { geometry in
        Color.clear
          .contentShape(Rectangle())
          .dropDestination(for: String.self) { payloads, location in
            guard canReorder, hasUniqueID, draft == nil, !isSaving, payloads.count == 1,
                  let revision, let payload = payloads.first,
                  payload.hasPrefix("\(dragToken)|")
            else { return false }

            let draggedID = String(payload.dropFirst(dragToken.count + 1))
            guard draggedID != command.id, !command.hasConflictingIdentity,
                  commands.contains(where: { $0.id == draggedID && !$0.hasConflictingIdentity })
            else { return false }

            let insertionOffset = offset + (location.y > geometry.size.height / 2 ? 1 : 0)
            update { try await configuration.moveCommand(revision, commandID: draggedID, toOffset: insertionOffset) }
            return true
          }
      }
    }
  }

  private func commandTitle(_ command: ConfigurationDocument.CommandRow) -> some View {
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
  }

  func editButton(for row: ConfigurationDocument.CommandRow, action: @escaping () -> Void) -> some View {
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
          .buttonStyle(EditorButtonStyle(positive: true))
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

  func update(_ operation: @escaping @MainActor () async throws -> Void) {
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

  func setEnabled(_ isEnabled: Bool, commandID: String, revision: EditorConfiguration.RenameDraft) {
    update { try await configuration.saveCommandEnabled(revision, commandID: commandID, isEnabled: isEnabled) }
  }

  func restoreShell(_ source: String, commandID: String, revision: EditorConfiguration.RenameDraft) {
    update {
      try await configuration.saveRevision(revision.snapshot, while: { configuration.matches(revision) }, update: {
        try $0.setLiteralInlineShellSource(source, commandID: commandID, at: revision.address)
      })
    }
  }

  func move(
    _ commandID: String, direction: ConfigurationFile.CommandMoveDirection, revision: EditorConfiguration.RenameDraft,
  ) {
    update { try await configuration.moveCommand(revision, commandID: commandID, direction: direction) }
  }
}
