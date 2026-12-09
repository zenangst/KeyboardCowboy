import Carbon
import Configuration
import KeyCodeSystem
import SwiftUI

extension DetailSplit {
  struct ShortcutRow: View {
    private typealias Modifier = EditorShortcutBadge.Modifier

    @Environment(EditorConfiguration.self) private var configuration
    @State private var layout: KeyCodeSystem.Layout?
    @State private var draft: EditorConfiguration.RenameDraft?
    @State private var editingSequence = false
    @State private var keyCode: UInt16?
    @State private var modifiers: Set<Modifier> = []
    @State private var confirmingRemoval = false
    @State private var isSaving = false
    @State private var error: String?

    let workflow: ConfigurationDocument.Workflow

    var body: some View {
      let canClear = configuration.canClearKeyboardShortcut
      let canClearSequence = configuration.canClearKeyboardSequence
      VStack {
        HStack {
          Label("Keyboard Shortcut", systemImage: "keyboard")
          Spacer()
          if let activation = workflow.keyboardActivation ?? workflow.keyboardModeActivation {
            EditorShortcutBadge(activation: activation, layout: layout)
          } else if workflow.keyboardSequenceActivation != nil {
            Text("Chord Chain").foregroundStyle(.secondary)
          } else if workflow.keyboardShortcuts != nil {
            Text("Legacy · Inactive").foregroundStyle(.secondary)
          } else {
            Text("None").foregroundStyle(.secondary)
          }
          if draft == nil, canClear || configuration.canEditKeyboardShortcut {
            let title: LocalizedStringKey = if canClear || workflow.keyboardActivation != nil {
              "Edit Shortcut…"
            } else if workflow.needsConsumingPeekShortcut {
              "Add Peek Shortcut…"
            } else {
              "Add Shortcut…"
            }
            Button(title) { edit(sequence: false) }
          }
          if draft == nil, canClearSequence || configuration.canEditKeyboardSequence {
            let title = canClearSequence ? "Edit Chord Chain…" : "Add Chord Chain…"
            Button(title) { edit(sequence: true) }
          }
        }
        if let sequence = workflow.keyboardSequenceActivation {
          sequenceSummary(sequence)
        }
        if workflow.keyboardActivation != nil || workflow.keyboardModeActivation != nil {
          Text("Saved in configuration. Live activation is not verified here.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if let status = configuration.keyboardShortcutStatus(for: workflow) {
          Text(status).font(.caption).foregroundStyle(.orange)
        }
        if let draft {
          if editingSequence {
            SequenceEditor(
              current: workflow.keyboardSequenceActivation, keys: keys, layout: layout,
              draft: draft, canClear: canClearSequence, error: error, cancel: { self.draft = nil },
              commit: { sequence in
                save {
                  if let sequence {
                    try await configuration.saveKeyboardSequence(draft, sequence: sequence)
                  } else {
                    try await configuration.clearKeyboardSequence(draft)
                  }
                }
              },
            )
            .disabled(isSaving)
          } else {
            editor(draft, canClear: canClear)
          }
        }
      }
      .onAppear { layout = try? KeyCodeSystem.Layout.current() }
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        layout = try? KeyCodeSystem.Layout.current()
      }
    }

    private func sequenceSummary(_ sequence: SequenceEditor.Sequence) -> some View {
      let chords = sequence.chords.map { chord in
        let modifiers = EditorShortcutBadge.modifiers.filter { modifier in
          chord.modifiers.contains { $0.rawValue == modifier.rawValue }
        }
        return (modifiers.map(\.rawValue.capitalized) + [keyName(chord.keyCode)]).joined(separator: " + ")
      }
      return VStack(alignment: .leading) {
        Text(chords.joined(separator: ", then "))
        Text(sequence.bundleIdentifier.map { "Only when \($0) is frontmost." } ?? "Global")
        if sequence.leaderKey == true {
          Text("Suppresses matched keystrokes and replays an unused prefix.")
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
    }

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

    private func editor(_ draft: EditorConfiguration.RenameDraft, canClear: Bool) -> some View {
      let canEdit = configuration.canEditKeyboardShortcut
      let modifiers = EditorShortcutBadge.modifiers.filter { self.modifiers.contains($0) }
      let issue: String? = if canEdit, let keyCode {
        configuration.keyboardShortcutIssue(draft, keyCode: keyCode, modifiers: modifiers)
      } else {
        nil
      }

      return VStack {
        if canEdit {
          ChordPicker(title: "Key", keys: keys, layout: layout, keyCode: $keyCode, modifiers: $modifiers)
          if workflow.needsConsumingPeekShortcut {
            Text("This new shortcut consumes its keystrokes and uses Peek’s built-in tap and hold behavior. The legacy trigger stays inactive. Activation requires review.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        if let message = error ?? issue {
          Text(message).font(.caption).foregroundStyle(.red)
        }
        HStack {
          if canClear {
            Button("Remove Shortcut…", role: .destructive) { confirmingRemoval = true }
          }
          Spacer()
          Button("Cancel", role: .cancel) {
            self.draft = nil
          }
          if canEdit {
            Button("Save") {
              guard let keyCode else { return }

              save { try await configuration.saveKeyboardShortcut(draft, keyCode: keyCode, modifiers: modifiers) }
            }
            .disabled(keyCode == nil || issue != nil)
          }
        }
      }
      .disabled(isSaving)
      .frame(maxWidth: .infinity, alignment: .leading)
      .surface(.quaternary)
      .alert("Remove Keyboard Shortcut?", isPresented: $confirmingRemoval) {
        Button("Cancel", role: .cancel) {}
        Button("Remove Shortcut", role: .destructive) {
          save { try await configuration.clearKeyboardShortcut(draft) }
        }
      } message: {
        Text("Automatic triggers will pause until you review the configuration again.")
      }
    }

    private func keyName(_ keyCode: UInt16) -> String {
      EditorShortcutBadge.keyName(keyCode, layout: layout)
    }

    private func edit(sequence: Bool) {
      guard let draft = configuration.renameDraft() else { return }

      keyCode = workflow.keyboardActivation?.keyCode
      modifiers = Set(workflow.keyboardActivation?.modifiers ?? [])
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

  struct ChordPicker: View {
    let title: String
    let keys: [UInt16]
    let layout: KeyCodeSystem.Layout?
    @Binding var keyCode: UInt16?
    @Binding var modifiers: Set<EditorShortcutBadge.Modifier>

    var body: some View {
      Picker(title, selection: $keyCode) {
        Text("Choose a key").tag(nil as UInt16?)
        if let keyCode, !keys.contains(keyCode) {
          Text(EditorShortcutBadge.keyName(keyCode, layout: layout)).tag(Optional(keyCode))
        }
        ForEach(keys, id: \.self) { key in
          Text(EditorShortcutBadge.keyName(key, layout: layout)).tag(Optional(key))
        }
      }
      ViewThatFits(in: .horizontal) {
        HStack { modifierToggles }
        VStack(alignment: .leading) { modifierToggles }
      }
    }

    private var modifierToggles: some View {
      ForEach(EditorShortcutBadge.modifiers, id: \.self) { modifier in
        Toggle(modifier.rawValue.capitalized, isOn: Binding(
          get: { modifiers.contains(modifier) },
          set: { enabled in
            if enabled {
              modifiers.insert(modifier)
            } else {
              modifiers.remove(modifier)
            }
          },
        ))
        .toggleStyle(.checkbox)
      }
    }
  }
}
