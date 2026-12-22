import Commands
import Configuration

extension EditorConfiguration {
  func saveWindowSystem(_ draft: RenameDraft, commandID: String?, kind: Command.WindowSystem.Kind) async throws {
    try await saveRevision(draft.snapshot, while: { matches(draft) }, update: { file in
      try file.setWindowSystem(at: draft.address, commandID: commandID, kind: kind)
    })
  }
}
