import Configuration
import SwiftUI

extension DetailSplit.CommandsSection {
  @ViewBuilder
  func commandEdits(
    _ command: ConfigurationDocument.CommandRow, revision: EditorConfiguration.RenameDraft, canReorder: Bool,
  ) -> some View {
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
    Button("Duplicate Command") {
      update { try await configuration.duplicateCommand(revision, commandID: command.id) }
    }
    .disabled(Self.hasStandaloneButton(commands))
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
      }
      if canReview(command) {
        ShellReviewButton(revision: revision, command: command)
          .disabled(draft != nil || isSaving)
      }
      Menu {
        commandEdits(command, revision: revision, canReorder: canReorder)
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
}
