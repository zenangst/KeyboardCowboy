import ApplicationCatalog
import Bonzai
import Carbon
import Commands
import Configuration
import FileSystem
import InputSourceSystem
import KeyCodeSystem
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
    @Environment(\.brand) var brand
    @State var draft: Draft?
    @State private var returnFocus: FocusTarget?
    @FocusState var keyboardFocus: FocusTarget?
    @State var removal: Removal?
    @State private var shellReview: EditorConfiguration.ShellReviewDraft?
    @State private var shellSavePreview: EditorConfiguration.ShellSavePreview?
    @State private var approvalRevision = 0
    @State private var approvalResult: ApprovalResult?
    @State private var actionResult: (
      revision: Int, availability: ConfigurationFile.CommandActionAvailability,
    )?

    struct ApprovalKey: Equatable {
      let detail: Int
      let approvals: Int
    }

    struct ApprovalResult {
      let key: ApprovalKey
      let statuses: [String: CommandApprovalProbe.Status]?
    }

    private var approvalKey: ApprovalKey {
      ApprovalKey(detail: configuration.detailRevision, approvals: approvalRevision)
    }

    func reviewPermissions(_ revision: EditorConfiguration.RenameDraft, commandID: String) {
      shellReview = configuration.shellReviewDraft(revision, commandID: commandID)
      if shellReview == nil { error = "This saved command does not have an eligible review." }
    }

    @State private var notificationDraft: (
      revision: EditorConfiguration.RenameDraft,
      action: ConfigurationFile.NotificationAction,
    )?
    @State var values = Values()
    @State private(set) var dragToken = UUID().uuidString
    @State var isSaving = false
    @State var isReviewing = false
    @State private var requiresReview = false
    @State var error: String?

    let commands: [ConfigurationDocument.CommandRow]
    let scroll: ScrollViewProxy

    var editing: Editing {
      Editing(configuration: configuration, commands: commands, values: $values, draft: $draft, error: $error)
    }

    var commandActionAvailability: ConfigurationFile.CommandActionAvailability? {
      guard actionResult?.revision == configuration.detailRevision else { return nil }

      return actionResult?.availability
    }

    var content: some View {
      let revision = configuration.renameDraft()
      let detailRevision = configuration.detailRevision
      let canRequestReview = !WorkflowEditorMain.isPrivateAcceptance && configuration.location?.isDefault == true
      let approvalKey = approvalKey
      let result = approvalResult?.key == approvalKey ? approvalResult : nil
      let isActive = configuration.selectedWorkflow?.isEnabled == true && configuration.selectedGroup?.isEnabled == true
      let observesApprovals = canRequestReview && revision != nil && commands.contains(where: canReview)
      let canReorder = revision.flatMap { $0.snapshot.file?.canReorderCommands(at: $0.address) } == true
      let matchesRevision = draft.map { configuration.matches($0.revision) }
      let isStale = requiresReview || matchesRevision == false
      let editorPlacement = EditorPlacement.resolve(
        commandID: draft?.commandID, hasDraft: draft != nil, isStale: isStale,
      )
      let canAddCommand = configuration.canRenameWorkflow && !Self.hasStandaloneButton(commands)
      VStack {
        HStack {
          Text("Commands")
            .font(.headline)
            .focusable(!canAddCommand)
            .focused($keyboardFocus, equals: .heading)
          Spacer()
          if configuration.canRenameWorkflow {
            NewCommandMenu(editing: editing) { action in
              notificationDraft = configuration.renameDraft().map { ($0, action) }
              error = nil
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

        if case .stale = editorPlacement, let draft {
          editor(draft, isStale: true)
        }

        CommandRows(rows: rows, scroll: scroll, enabled: draft == nil && !isSaving) { row, selected, select in
          if let draft, row.unique, editorPlacement == .command(row.command.id) {
            editor(draft, command: row.command, isStale: false)
          } else {
            let editable = row.unique && !row.command.hasConflictingIdentity ? revision : nil
            let approval = approvalStatuses(
              row.command, canRequestReview: canRequestReview && editable != nil,
              result: result, workflowActive: isActive,
            )
            let available = draft == nil && !isSaving
            CommandRow(
              row: row, selected: selected, select: select, commands: commands, inputSources: values.inputSources,
              dragToken: canReorder && editable != nil && available ? dragToken : nil,
            ) {
              if let editable {
                rowActions(row.command, revision: editable, canReorder: canReorder, approval: approval)
              }
            } edits: {
              if let editable, available {
                commandEdits(row.command, revision: editable, canReorder: canReorder, approval: approval)
              }
            } approval: {
              ShellReviewButton(statuses: approval, commandName: row.command.editorDisplayName) {
                if let editable { reviewPermissions(editable, commandID: row.command.id) }
              }
              .disabled(!available)
            } move: { id, offset in
              guard let editable else { return }

              update { try await configuration.moveCommand(editable, commandID: id, toOffset: offset) }
            }
            .padding(.vertical, \.small)
          }
        }

        if case .newCommand = editorPlacement, let draft {
          editor(draft, isStale: false)
        }
      }
      .sheet(item: $shellReview) { ShellReviewSheet(draft: $0) }
      .modifier(ShellSaveConfirmation(preview: $shellSavePreview, save: save))
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        approvalRevision &+= 1
      }
      .task(id: observesApprovals) {
        if observesApprovals, let location = configuration.location {
          await observeApprovals(at: EditorConfiguration.ShellApprovalContext.manualURL(at: location))
        }
      }
      .task(id: observesApprovals) {
        if observesApprovals, let location = configuration.location {
          await observeApprovals(at: InlineShellApproval.keyboardApprovalURL(at: location))
        }
      }
      .task(id: approvalKey) {
        if observesApprovals, let revision { await loadApprovals(revision, key: approvalKey) }
      }
      .task(id: detailRevision) {
        guard let revision else { return }

        let availability = await revision.commandActionAvailability()
        guard !Task.isCancelled, detailRevision == configuration.detailRevision else { return }

        actionResult = (detailRevision, availability)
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

    private func loadApprovals(_ revision: EditorConfiguration.RenameDraft, key: ApprovalKey) async {
      guard key == approvalKey, let location = configuration.location else { return }

      let ids = rows.filter { $0.unique && !$0.command.hasConflictingIdentity && canReview($0.command) }
        .map(\.command.id)
      guard !ids.isEmpty else { return }

      let layout = (try? KeyCodeSystem.Layout.ShortcutLookup.current())?.fingerprint
      let statuses = await CommandApprovalProbe.inspect(revision, at: location, commandIDs: ids, layout: layout)
      guard !Task.isCancelled, key == approvalKey,
            layout == (try? KeyCodeSystem.Layout.ShortcutLookup.current())?.fingerprint else { return }

      approvalResult = ApprovalResult(key: key, statuses: statuses)
    }

    private func observeApprovals(at url: URL) async {
      guard let observer = try? FileSystem.FileObserver(at: url) else { return }

      for await _ in observer.changes { approvalRevision &+= 1 }
    }
  }
}

extension DetailSplit.CommandsSection {
  func closeEditor(_ draft: Draft) {
    self.draft = nil
    shellSavePreview = nil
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

  func reload(_ draft: Draft) {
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
        let shellEdit = try draft.shellEdit.flatMap {
          try configuration.beginShellEdit(revision, commandID: $0.commandID)
        }
        self.draft = Draft(revision: revision, commandID: draft.commandID, kind: reviewedKind, shellEdit: shellEdit)
        requiresReview = false
      } catch {
        self.error = error.localizedDescription
      }
    }
  }

  func save(_ draft: Draft) {
    guard !isSaving, !isReviewing, !requiresReview, configuration.matches(draft.revision) else { return }

    let snapshot = values
    saveCommand {
      if let shellEdit = draft.shellEdit {
        let preview = try await configuration.previewShellSave(shellEdit, source: snapshot.input)
        if preview.hasChanges {
          shellSavePreview = preview
          return
        }
        try await configuration.saveShell(preview, renew: false)
      } else {
        try await snapshot.save(draft, configuration: configuration)
      }
      closeEditor(draft)
    }
  }

  private func save(_ preview: EditorConfiguration.ShellSavePreview, renew: Bool) {
    guard !isSaving, !isReviewing, !requiresReview, let draft,
          values.input.utf8.elementsEqual(preview.source.utf8) else { return }

    saveCommand {
      try await configuration.saveShell(preview, renew: renew)
      closeEditor(draft)
    }
  }

  private func saveCommand(_ operation: @escaping @MainActor () async throws -> Void) {
    isSaving = true
    error = nil
    Task {
      defer { isSaving = false }
      do {
        try await operation()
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
      try await configuration.saveRevision(
        revision.snapshot, while: { configuration.matches(revision) }, preservingApprovals: false,
        update: { try $0.setLiteralInlineShellSource(source, commandID: commandID, at: revision.address) },
      )
    }
  }

  func move(
    _ commandID: String, direction: ConfigurationFile.CommandMoveDirection, revision: EditorConfiguration.RenameDraft,
  ) {
    update { try await configuration.moveCommand(revision, commandID: commandID, direction: direction) }
  }
}
