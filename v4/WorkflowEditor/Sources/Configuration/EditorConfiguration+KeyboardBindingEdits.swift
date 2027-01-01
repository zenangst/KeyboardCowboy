import Configuration
import KeyCodeSystem

extension EditorConfiguration {
  struct RenameDraft: Identifiable, Sendable {
    let address: ConfigurationWriter.WorkflowAddress
    let snapshot: ConfigurationDocument
    let name: String

    var id: ConfigurationWriter.WorkflowAddress { address }
    var bindingLength: Int? {
      guard let file = snapshot.file, let workflow = try? file.workflow(at: address),
            workflow.keyboardSequenceActivation?.heldLeader != true else { return nil }

      if let reviewedLength = workflow.editableBindingChords?.count { return reviewedLength }
      guard let count = workflow.keyboardBinding?.shortcuts.count,
            (1 ... ConfigurationDocument.Workflow.KeyboardSequenceActivation.supportedLengths.upperBound)
              .contains(count) else { return nil }

      return count
    }
  }

  func clearKeyboardShortcut(_ draft: RenameDraft) async throws {
    if let workflow = try draft.snapshot.file?.workflow(at: draft.address), workflow.keyboardBinding != nil {
      try await clearTypedKeyboardBinding(draft)
      return
    }
    let layout = try? KeyCodeSystem.Layout.ShortcutLookup.current()
    try await saveWorkflow(draft) { file in
      if let layout {
        try file.clearKeyboardShortcut(at: draft.address, layout: layout)
      } else {
        try file.clearKeyboardShortcut(at: draft.address)
      }
    }
  }

  func saveKeyboardShortcut(
    _ draft: RenameDraft, keyCode: UInt16, modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
  ) async throws {
    if draft.bindingLength != nil {
      return try await saveBindingChords(draft, chords: [.init(keyCode: keyCode, modifiers: modifiers)])
    }
    let layout = try? KeyCodeSystem.Layout.ShortcutLookup.current()
    try await saveWorkflow(draft) { file in
      try file.setKeyboardShortcut(at: draft.address, keyCode: keyCode, modifiers: modifiers, layout: layout)
    }
  }

  func saveKeyboardSequence(
    _ draft: RenameDraft, sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
  ) async throws {
    if draft.bindingLength != nil {
      if try draft.snapshot.file?.workflow(at: draft.address).keyboardBinding?.shortcuts.last?.key == "any" {
        guard sequence.bundleIdentifier == nil, sequence.leaderKey != true, sequence.heldLeader != true,
              sequence.minimumHoldMilliseconds == nil, sequence.allowRepeat != true
        else {
          throw ConfigurationWriter.SaveError.invalidKeyboardSequence
        }

        let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
        return try await saveRevision(
          draft.snapshot,
          while: { matches(draft) && layout.isCurrent },
          update: { try $0.setWildcardBindingPrefix(at: draft.address, chords: sequence.chords, layout: layout) },
        )
      }
      return try await saveBindingChords(draft, chords: sequence.chords)
    }
    let layout = try? KeyCodeSystem.Layout.ShortcutLookup.current()
    try await saveWorkflow(draft) { file in
      try file.setKeyboardSequence(at: draft.address, sequence: sequence, layout: layout)
    }
  }

  func clearKeyboardSequence(_ draft: RenameDraft) async throws {
    if let workflow = try draft.snapshot.file?.workflow(at: draft.address), workflow.keyboardBinding != nil {
      try await clearTypedKeyboardBinding(draft)
      return
    }
    try await saveWorkflow(draft) { file in
      try file.clearKeyboardSequence(at: draft.address)
    }
  }

  func clearTypedKeyboardBinding(
    _ draft: RenameDraft,
    isLayoutCurrent: @MainActor (KeyCodeSystem.Layout.ShortcutLookup) -> Bool = { $0.isCurrent },
  ) async throws {
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    try await saveRevision(
      draft.snapshot,
      while: { matches(draft) && isLayoutCurrent(layout) },
      update: { try $0.clearBinding(at: draft.address, layout: layout) },
    )
  }

  func keyboardSequenceIssue(
    _ draft: RenameDraft, sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
  ) -> String? {
    guard matches(draft), var file = draft.snapshot.file else {
      return ConfigurationWriter.SaveError.conflict.localizedDescription
    }

    if selectedWorkflow?.keyboardBinding != nil { return nil }
    do {
      try file.setKeyboardSequence(at: draft.address, sequence: sequence, layout: try? .current())
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  private func saveBindingChords(
    _ draft: RenameDraft, chords: [ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord],
  ) async throws {
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    try await saveWorkflow(draft) { file in
      try file.setBindingChords(at: draft.address, chords: chords, layout: layout)
    }
  }
}
