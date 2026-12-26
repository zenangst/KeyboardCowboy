import Configuration
import KeyCodeSystem
import SwiftUI

extension DetailSplit {
  @Injectable
  struct ShortcutEditor: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var confirmingRemoval = false

    let workflow: ConfigurationDocument.Workflow
    let draft: EditorConfiguration.RenameDraft
    let keys: [UInt16]
    let layout: KeyCodeSystem.Layout?
    let shortcuts: ShortcutPresentation
    @Binding var keyCode: UInt16?
    @Binding var modifiers: Set<EditorShortcutBadge.Modifier>
    let error: String?
    let isSaving: Bool
    let cancel: () -> Void
    let save: (@escaping @MainActor () async throws -> Void) -> Void

    var content: some View {
      let canEdit = shortcuts.canEditShortcut
      let selectedModifiers = EditorShortcutBadge.modifiers.filter { modifiers.contains($0) }
      let issue: String? = if canEdit, draft.bindingLength == nil, let keyCode {
        configuration.keyboardShortcutIssue(draft, keyCode: keyCode, modifiers: selectedModifiers, layout: layout)
      } else {
        nil
      }

      let controls = HStack {
        if shortcuts.canClearShortcut {
          Button("Remove Shortcut…", role: .destructive) { confirmingRemoval = true }
        }
        Spacer()
        Button("Cancel", role: .cancel, action: cancel)
        if canEdit {
          Button("Save") {
            guard let keyCode else { return }

            save {
              try await configuration.saveKeyboardShortcut(draft, keyCode: keyCode, modifiers: selectedModifiers)
            }
          }
          .buttonStyle(EditorButtonStyle(positive: true))
          .disabled(keyCode == nil || issue != nil)
        }
      }

      VStack {
        if canEdit {
          ChordPicker(title: "Key", keys: keys, layout: layout, keyCode: $keyCode, modifiers: $modifiers)
          peekExplanation
        }
        if let message = error ?? issue {
          Text(message)
            .font(.caption)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        controls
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

    @ViewBuilder private var peekExplanation: some View {
      if workflow.needsConsumingPeekShortcut {
        Text(
          """
          This new shortcut consumes its keystrokes and uses Peek’s built-in tap and hold behavior. The legacy \
          trigger stays inactive. Activation requires review.
          """,
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
  }
}
