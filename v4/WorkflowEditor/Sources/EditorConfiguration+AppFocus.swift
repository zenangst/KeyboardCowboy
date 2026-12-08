import Commands
import Configuration

extension EditorConfiguration {
  func saveAppFocus(
    _ draft: RenameDraft, commandID: String?, bundleIdentifier: String,
    tiling: Command.AppFocus.Tiling?, createNewWindow: Bool, hideOtherApps: Bool,
  ) async throws {
    try await saveRevision(draft.snapshot, while: { matches(draft) }) { file in
      try file.setAppFocus(
        at: draft.address, commandID: commandID, bundleIdentifier: bundleIdentifier,
        tiling: tiling, createNewWindow: createNewWindow, hideOtherApps: hideOtherApps,
      )
    }
  }
}
