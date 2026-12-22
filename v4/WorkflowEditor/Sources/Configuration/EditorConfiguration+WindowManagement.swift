import Commands
import Configuration

extension EditorConfiguration {
  func saveWindowManagement(
    _ draft: RenameDraft,
    commandID: String?,
    kind: Command.WindowManagement.Kind,
  ) async throws {
    try await saveRevision(draft.snapshot, while: { matches(draft) }, update: { file in
      try file.setWindowManagement(at: draft.address, commandID: commandID, kind: kind)
    })
  }
}
