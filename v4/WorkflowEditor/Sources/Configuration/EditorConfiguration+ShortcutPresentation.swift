import Configuration
import KeyboardTriggers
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

  enum BindingBlocker: Equatable, Sendable {
    case wildcard, layoutUnavailable, unresolvedChords
  }

  let layout: KeyCodeSystem.Layout.ShortcutLookup?
  var bindingChords: [Chord]?
  var wildcardPrefix: [Chord]?
  var bindingBlocker: BindingBlocker?
  var inspectionBinding: KeyboardTriggers.Binding?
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
    result.inspectionBinding = SavedShortcutInspection.unresolvedBinding(in: workflow, layout: layout)
    guard let draft, let file = draft.snapshot.file else { return result }

    let address = draft.address
    guard let target = try? file.workflow(at: address) else { return result }

    let chord = layout.flatMap { file.editableKeyboardShortcutChord(at: address, layout: $0) }
    guard !Task.isCancelled else { return nil }

    result.editableChord = chord
    if let length = draft.bindingLength {
      if result.bindingChords == nil {
        result.useUnresolvedBinding(target, length: length, file: file, address: address)
        return result
      }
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

  private mutating func useUnresolvedBinding(
    _ workflow: Workflow, length: Int, file: ConfigurationFile, address: ConfigurationWriter.WorkflowAddress,
  ) {
    wildcardPrefix = layout.flatMap { file.wildcardBindingPrefix(at: address, layout: $0) }
    canEditSequence = wildcardPrefix != nil
    bindingBlocker = if canEditSequence {
      nil
    } else if workflow.keyboardBinding?.shortcuts.last?.key == "any" {
      .wildcard
    } else if layout == nil {
      .layoutUnavailable
    } else {
      .unresolvedChords
    }
    guard let layout, !Task.isCancelled else { return }

    // Removal has independent ownership guards and need not resolve the saved keys.
    var copy = file
    guard (try? copy.clearBinding(at: address, layout: layout)) != nil else { return }

    canClearShortcut = length == 1
    canClearSequence = length > 1
  }
}
