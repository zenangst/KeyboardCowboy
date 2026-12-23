import Configuration
import SwiftUI

extension DetailSplit.CommandsSection {
  @ViewBuilder
  func commandEdits(
    _ command: ConfigurationDocument.CommandRow, revision: EditorConfiguration.RenameDraft, canReorder: Bool,
  ) -> some View {
    if canReview(command) {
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
      removal = Removal(revision: revision, commandID: command.id, name: command.name)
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
      if canReview(command), command.isEffectivelyEnabled, configuration.selectedWorkflow?.isEnabled == true {
        ShellReviewButton(revision: revision, command: command, isPresented: showingShellReview) {
          reviewPermissions(revision, commandID: command.id)
        }
        .disabled(draft != nil || isSaving)
      }
      Menu {
        commandEdits(command, revision: revision, canReorder: canReorder)
      } label: {
        Label("Actions for \(command.name)", systemImage: "ellipsis")
          .labelStyle(.iconOnly)
      }
      .buttonStyle(EditorButtonStyle(toolbar: true))
      .accessibilityLabel("Actions for \(command.name)")
      .help("Actions for \(command.name)")
      .focused($keyboardFocus, equals: .actions(command.id))
      .disabled(draft != nil || isSaving)
    }
    .fixedSize()
  }
}
