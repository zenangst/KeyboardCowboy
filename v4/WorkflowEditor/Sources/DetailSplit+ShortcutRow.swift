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
    @State private var keyCode: UInt16?
    @State private var modifiers: Set<Modifier> = []
    @State private var confirmingRemoval = false
    @State private var isSaving = false
    @State private var error: String?

    let workflow: ConfigurationDocument.Workflow

    var body: some View {
      let canClear = configuration.canClearKeyboardShortcut
      VStack {
        HStack {
          Label("Keyboard Shortcut", systemImage: "keyboard")
          Spacer()
          if let activation = workflow.keyboardActivation ?? workflow.keyboardModeActivation {
            EditorShortcutBadge(activation: activation, layout: layout)
          } else if workflow.keyboardSequenceActivation != nil {
            Text("Sequence · Read-only").foregroundStyle(.secondary)
          } else if workflow.keyboardShortcuts != nil {
            Text("Legacy · Inactive").foregroundStyle(.secondary)
          } else {
            Text("None").foregroundStyle(.secondary)
          }
          if draft == nil, canClear || configuration.canEditKeyboardShortcut {
            let title = canClear || workflow.keyboardActivation != nil ? "Edit Shortcut…" : "Add Shortcut…"
            Button(title) { edit() }
          }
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
          editor(draft, canClear: canClear)
        }
      }
      .onAppear { layout = try? KeyCodeSystem.Layout.current() }
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        layout = try? KeyCodeSystem.Layout.current()
      }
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
          let keys = keys
          Picker("Key", selection: $keyCode) {
            Text("Choose a key").tag(nil as UInt16?)
            if let keyCode, !keys.contains(keyCode) {
              Text(keyName(keyCode)).tag(Optional(keyCode))
            }
            ForEach(keys, id: \.self) { key in
              Text(keyName(key)).tag(Optional(key))
            }
          }
          ViewThatFits(in: .horizontal) {
            HStack { modifierToggles }
            VStack(alignment: .leading) { modifierToggles }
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

    private func keyName(_ keyCode: UInt16) -> String {
      EditorShortcutBadge.keyName(keyCode, layout: layout)
    }

    private func edit() {
      guard let draft = configuration.renameDraft() else { return }

      keyCode = workflow.keyboardActivation?.keyCode
      modifiers = Set(workflow.keyboardActivation?.modifiers ?? [])
      error = nil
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
}
