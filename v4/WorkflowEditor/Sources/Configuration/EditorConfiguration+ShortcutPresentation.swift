import Configuration
import KeyCodeSystem

extension EditorConfiguration {
  func shortcutPresentation(
    layout: KeyCodeSystem.Layout.ShortcutLookup?,
  ) async -> ShortcutPresentation? {
    guard !Task.isCancelled, let workflow = selectedWorkflow else { return nil }

    let revision = detailRevision
    let presentation = await ShortcutPresentation.resolve(workflow: workflow, draft: renameDraft(), layout: layout)
    guard !Task.isCancelled, detailRevision == revision else { return nil }

    return presentation
  }
}

struct ShortcutPresentation: Sendable {
  typealias Workflow = ConfigurationDocument.Workflow
  typealias Chord = Workflow.KeyboardSequenceActivation.Chord

  let layout: KeyCodeSystem.Layout.ShortcutLookup?
  var bindingChords: [Chord]?
  var editableChord: Chord?
  var canEditShortcut = false
  var canClearShortcut = false
  var canEditSequence = false
  var canClearSequence = false

  @MainActor var isCurrentLayout: Bool {
    if let layout { return layout.isCurrent }
    return (try? KeyCodeSystem.Layout.ShortcutLookup.current()) == nil
  }

  @concurrent static func resolve(
    workflow: Workflow, draft: EditorConfiguration.RenameDraft?, layout: KeyCodeSystem.Layout.ShortcutLookup?,
  ) async -> Self? {
    guard !Task.isCancelled else { return nil }

    var result = Self(layout: layout, bindingChords: layout.flatMap { workflow.bindingChords(layout: $0) })
    guard let draft, let file = draft.snapshot.file else { return result }

    let address = draft.address
    guard let target = try? file.workflow(at: address) else { return result }

    let chord = layout.flatMap { file.editableKeyboardShortcutChord(at: address, layout: $0) }
    guard !Task.isCancelled else { return nil }

    result.editableChord = chord
    if let length = draft.bindingLength {
      result.canEditShortcut = length == 1
      result.canEditSequence = length > 1
    } else {
      result.canEditShortcut = chord != nil || (try? file.checkKeyboardShortcutEligibility(at: address)) != nil
      result.canEditSequence = (try? file.checkKeyboardSequenceEligibility(at: address)) != nil
    }
    if let binding = target.keyboardBinding {
      result.canClearSequence = target.keyboardSequenceActivation?.heldLeader == true || binding.shortcuts.count > 1
      result.canClearShortcut = !result.canClearSequence
    } else {
      result.canClearShortcut = chord != nil || file.canClearKeyboardShortcut(at: address)
      result.canClearSequence = file.canClearKeyboardSequence(at: address)
    }
    return result
  }
}
