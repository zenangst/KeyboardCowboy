import Commands
import Configuration

extension EditorConfiguration {
  func addMenuSelection(
    _ draft: RenameDraft, button: String, popup: String, title: String,
    key: Command.KeyboardSequence.LayoutPlayback.Key,
  ) async throws {
    try await saveRevision(draft.snapshot, while: { matches(draft) }, update: { file in
      try file.appendMenuSelection(at: draft.address, button: button, popup: popup, title: title, key: key)
    })
  }

  func addFinalKey(
    _ draft: RenameDraft, text: String?, description: String, key: Command.KeyboardSequence.LayoutPlayback.Key,
  ) async throws {
    try await saveRevision(draft.snapshot, while: { matches(draft) }, update: { file in
      try file.appendFinalKey(at: draft.address, text: text, description: description, key: key)
    })
  }
}
