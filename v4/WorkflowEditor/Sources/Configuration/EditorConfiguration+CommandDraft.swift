import Configuration
import Foundation

extension EditorConfiguration {
  enum CommandDraftError: LocalizedError, Equatable {
    case changedCommand
    case standaloneButton

    var errorDescription: String? {
      switch self {
      case .changedCommand:
        """
        This command changed in the current revision. Copy any draft values you want to keep, then cancel and reopen \
        the command.
        """
      case .standaloneButton:
        "This workflow now contains commands that cannot be combined with this command."
      }
    }
  }

  func canStartCommandDraft(for row: ConfigurationDocument.CommandRow) -> Bool {
    guard let revision = renameDraft(), let file = revision.snapshot.file,
          let workflow = try? file.workflow(at: revision.address) else { return false }

    return (try? checkCommandRow(row, in: workflow)) != nil
  }

  func reloadCommandDraft(
    _ draft: RenameDraft, commandID: String?,
  ) async throws -> (revision: RenameDraft, workflow: ConfigurationDocument.Workflow) {
    let revision = try await reloadRenameDraft(draft)
    guard let originalFile = draft.snapshot.file, let file = revision.snapshot.file else {
      throw ConfigurationWriter.SaveError.unsupportedSource
    }

    let original = try originalFile.workflow(at: draft.address)
    let workflow = try file.workflow(at: revision.address)
    if let commandID {
      let oldRows = original.commands.filter { $0.id == commandID }
      guard oldRows.count == 1 else {
        throw ConfigurationWriter.SaveError.commandNotFound
      }

      try checkCommandRow(oldRows[0], in: workflow)
    }
    return (revision, workflow)
  }

  private func checkCommandRow(
    _ row: ConfigurationDocument.CommandRow,
    in workflow: ConfigurationDocument.Workflow,
  ) throws {
    let currentRows = workflow.commands.filter { $0.id == row.id }
    guard !row.id.isEmpty, currentRows.count == 1 else {
      throw ConfigurationWriter.SaveError.commandNotFound
    }

    // shortcut: Require an unchanged row until command editors support field-by-field review.
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard try encoder.encode(row) == encoder.encode(currentRows[0]) else {
      throw CommandDraftError.changedCommand
    }
  }
}

extension EditorConfiguration.RenameDraft {
  @concurrent func commandActionAvailability() async -> ConfigurationFile.CommandActionAvailability {
    snapshot.file?.commandActionAvailability(at: address) ?? .init()
  }
}
