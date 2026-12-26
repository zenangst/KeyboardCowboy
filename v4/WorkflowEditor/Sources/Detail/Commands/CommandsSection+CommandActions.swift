import Configuration
import SwiftUI

extension DetailSplit.CommandsSection {
  func shellApproval(
    _ command: ConfigurationDocument.CommandRow, revision: EditorConfiguration.RenameDraft?,
  ) -> some View {
    ShellReviewButton(
      revision: revision, command: command, isReviewable: canReview(command),
      isActive: command.isEffectivelyEnabled && configuration.selectedWorkflow?.isEnabled == true &&
        configuration.selectedGroup?.isEnabled == true,
    ) {
      if let revision { reviewPermissions(revision, commandID: command.id) }
    }
    .disabled(draft != nil || isSaving)
  }

  @ViewBuilder
  func commandEdits(
    _ command: ConfigurationDocument.CommandRow, revision: EditorConfiguration.RenameDraft, canReorder: Bool,
  ) -> some View {
    if canReview(command),
       configuration.shellReviewDraft(revision, commandID: command.id, includeKeyboardDetails: false) != nil {
      Button("Manage Permissions…") { reviewPermissions(revision, commandID: command.id) }
    }
    if case .unsupported = command.content, let shell = command.editableLiteralInlineShell {
      Button("Restore Imported Shell Script") {
        restoreShell(shell.source, commandID: command.id, revision: revision)
      }
    }
    Button(command.isEffectivelyEnabled ? "Disable" : "Enable") {
      setEnabled(!command.isEffectivelyEnabled, commandID: command.id, revision: revision)
    }
    .disabled(command.editableShellSource?.command.shellExecution?.isTemplate == true)
    if canReorder {
      Button("Move Up") { move(command.id, direction: .up, revision: revision) }
        .disabled(command.id == commands.first?.id)
      Button("Move Down") { move(command.id, direction: .down, revision: revision) }
        .disabled(command.id == commands.last?.id)
    }
    Divider()
    Button("Duplicate Command") {
      update { try await configuration.duplicateCommand(revision, commandID: command.id) }
    }
    .disabled(Self.hasStandaloneButton(commands) || command.editableUIElementButton != nil)
    Button("Remove Command…", role: .destructive) {
      removal = Removal(revision: revision, commandID: command.id, name: command.editorDisplayName)
    }
  }

  func rowActions(
    _ command: ConfigurationDocument.CommandRow, revision: EditorConfiguration.RenameDraft, canReorder: Bool,
  ) -> some View {
    HStack {
      if let action = editing.editAction(command) {
        editButton(for: command, action: action)
          .buttonStyle(EditorButtonStyle(toolbar: true))
      }
      Menu {
        commandEdits(command, revision: revision, canReorder: canReorder)
      } label: {
        Label("Actions for \(command.editorDisplayName)", systemImage: "ellipsis")
          .labelStyle(.iconOnly)
      }
      .buttonStyle(EditorButtonStyle(toolbar: true))
      .accessibilityLabel("Actions for \(command.editorDisplayName)")
      .help("Actions for \(command.editorDisplayName)")
      .focused($keyboardFocus, equals: .actions(command.id))
      .disabled(draft != nil || isSaving)
    }
    .fixedSize()
  }
}
