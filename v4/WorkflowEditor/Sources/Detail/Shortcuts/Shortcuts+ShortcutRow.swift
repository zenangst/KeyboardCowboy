import Carbon
import Commands
import Configuration
import KeyCodeSystem
import SwiftUI
import UniformTypeIdentifiers

extension DetailSplit {
  @Injectable
  struct ShortcutRow: View {
    private typealias Modifier = EditorShortcutBadge.Modifier

    @Environment(EditorConfiguration.self) private var configuration
    @State private var layout: KeyCodeSystem.Layout?
    @State private var draft: EditorConfiguration.RenameDraft?
    @State private var editingSequence = false
    @State private var keyCode: UInt16?
    @State private var modifiers: Set<Modifier> = []
    @State private var isSaving = false
    @State private var error: String?

    let workflow: ConfigurationDocument.Workflow
    let shortcuts: ShortcutPresentation?
    let detailRevision: Int

    var content: some View {
      let bindingChords = shortcuts?.bindingChords
      let editableChord = shortcuts?.editableChord
      let showsLegacy = shortcuts.map { $0.editableChord == nil && !$0.canEditShortcut } == true
      let hasHeldBinding = workflow.keyboardBinding != nil && workflow.keyboardSequenceActivation?.heldLeader == true
      VStack {
        ShortcutHeader(
          workflow: workflow, shortcuts: shortcuts, layout: layout, hasDraft: draft != nil, edit: edit,
        )
        if configuration.selectedGroup?.isEnabled == false {
          Text("This group is disabled. Its shortcuts are inactive.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if let sequence = workflow.keyboardSequenceActivation {
          SequenceSummary(sequence: sequence, layout: layout)
        }
        if let blocker = shortcuts?.bindingBlocker {
          Text(bindingMessage(blocker))
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if bindingChords != nil, let route = workflow.importedKeyboardRoute {
          if let label = LegacyShortcutSummary(workflow: workflow)?.text { Text(label) }
          Text("Scope: \(route.scopeDescription)")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if showsLegacy, !hasHeldBinding, let legacy = LegacyShortcutSummary(workflow: workflow) {
          LegacyShortcutDetails(
            workflow: workflow, legacy: legacy, layout: layout, revision: importRevision,
            isSaving: isSaving, error: error, save: save,
          )
        }
        if draft == nil, let binding = shortcuts?.inspectionBinding {
          SavedShortcutInspector(binding: binding)
            .id(detailRevision)
        }
        if let draft, let shortcuts, editingSequence {
          SequenceEditor(
            current: workflow.keyboardSequenceActivation,
            shortcuts: shortcuts,
            keys: keys, layout: layout,
            draft: draft, error: error, cancel: { self.draft = nil },
            commit: { saveSequence($0, draft: draft) },
          )
          .disabled(isSaving)
        } else if let draft, let shortcuts {
          ShortcutEditor(
            workflow: workflow, draft: draft, keys: keys, layout: layout,
            shortcuts: shortcuts, keyCode: $keyCode, modifiers: $modifiers,
            error: error, isSaving: isSaving,
            cancel: { self.draft = nil },
            save: save,
          )
        }
        if draft != nil, editableChord != nil || (bindingChords != nil && workflow.importedKeyboardRoute != nil) {
          Text("New modifiers use their left-side key. Existing modifier sides are preserved.")
            .font(.caption)
        }
      }
      .onAppear {
        layout = try? KeyCodeSystem.Layout.current()
      }
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        layout = try? KeyCodeSystem.Layout.current()
        if draft?.bindingLength != nil || editableChord != nil {
          draft = nil
          editingSequence = false
          keyCode = nil
          modifiers = []
          error = nil
        }
      }
    }

    private func saveSequence(_ sequence: SequenceEditor.Sequence?, draft: EditorConfiguration.RenameDraft) {
      save {
        if let sequence {
          if let shortcuts, shortcuts.wildcardPrefix != nil, !shortcuts.isCurrentLayout {
            throw ConfigurationWriter.SaveError.conflict
          }
          try await configuration.saveKeyboardSequence(draft, sequence: sequence)
        } else {
          try await configuration.clearKeyboardSequence(draft)
        }
      }
    }

    private var importRevision: EditorConfiguration.RenameDraft? {
      guard draft == nil, workflow.importedKeyboardRoute == nil,
            workflow.reviewedOriginalKeyCode == nil, workflow.keyboardBinding == nil,
            workflow.keyboardActivation == nil, workflow.keyboardModeActivation == nil,
            workflow.keyboardSequenceActivation == nil,
            let revision = configuration.renameDraft(), revision.address.workflowID == workflow.id
      else { return nil }

      return revision
    }
  }
}

extension DetailSplit.ShortcutRow {
  private var keys: [UInt16] {
    let modifiers = [
      kVK_Command, kVK_RightCommand, kVK_Control, kVK_RightControl, kVK_Option, kVK_RightOption,
      kVK_Shift, kVK_RightShift, kVK_CapsLock, kVK_Function,
    ]
    return (0 ..< 128)
      .map(UInt16.init)
      .filter { !modifiers.contains(Int($0)) && EditorShortcutBadge.keyLegend($0, layout: layout) != nil }
      .sorted { keyName($0).localizedStandardCompare(keyName($1)) == .orderedAscending }
  }

  private func bindingMessage(_ blocker: ShortcutPresentation.BindingBlocker) -> LocalizedStringKey {
    switch blocker {
    case .wildcard:
      "This Any Key chain is read-only if its prefix cannot be resolved or overlaps a reserved chord."
    case .layoutUnavailable:
      "The current keyboard layout is unavailable."
    case .unresolvedChords:
      "The picker cannot edit this saved binding on the current layout."
    }
  }

  private func keyName(_ keyCode: UInt16) -> String {
    EditorShortcutBadge.keyName(keyCode, layout: layout)
  }

  private func edit(sequence: Bool) {
    guard detailRevision == configuration.detailRevision, let shortcuts, shortcuts.isCurrentLayout,
          let draft = configuration.renameDraft() else { return }

    let chord = shortcuts.bindingChords?.first ?? shortcuts.editableChord
    keyCode = workflow.keyboardActivation?.keyCode ?? chord?.keyCode
    modifiers = Set(workflow.keyboardActivation?.modifiers ?? chord?.modifiers ?? [])
    error = nil
    editingSequence = sequence
    self.draft = draft
  }

  private func save(_ action: @escaping @MainActor () async throws -> Void) {
    isSaving = true
    error = nil
    Task {
      defer { isSaving = false }
      do {
        try await action()
        draft = nil
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
}
