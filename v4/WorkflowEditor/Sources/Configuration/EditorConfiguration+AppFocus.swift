import Commands
import Configuration

extension EditorConfiguration {
  func saveAppFocus(
    _ draft: RenameDraft, commandID: String?, bundleIdentifier: String,
    tiling: Command.AppFocus.Tiling?, options: (createNewWindow: Bool, hideOtherApps: Bool),
  ) async throws {
    try await saveRevision(draft.snapshot, while: { matches(draft) }, update: { file in
      try file.setAppFocus(
        at: draft.address, commandID: commandID, bundleIdentifier: bundleIdentifier,
        tiling: tiling, options: options,
      )
    })
  }
}
