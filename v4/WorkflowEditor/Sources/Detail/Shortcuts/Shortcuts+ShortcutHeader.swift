import Configuration
import KeyCodeSystem
import SwiftUI

extension DetailSplit {
  @Injectable
  struct ShortcutHeader: View {
    @Environment(EditorConfiguration.self) private var configuration

    let workflow: ConfigurationDocument.Workflow
    let layout: KeyCodeSystem.Layout?
    let hasDraft: Bool
    let canClear: Bool
    let canClearSequence: Bool
    let edit: (Bool) -> Void

    var content: some View {
      HStack {
        Label("Keyboard Shortcut", systemImage: "keyboard")
        Spacer()
        if let activation = workflow.keyboardActivation ?? workflow.keyboardModeActivation {
          EditorShortcutBadge(activation: activation, layout: layout)
        } else if workflow.keyboardSequenceActivation != nil {
          Text("Chord Chain").foregroundStyle(.secondary)
        } else if workflow.importedKeyboardRoute != nil || workflow.reviewedOriginalKeyCode != nil {
          Text("Original v3 Shortcut").foregroundStyle(.secondary)
        } else {
          Text("None").foregroundStyle(.secondary)
        }
        if !hasDraft, canClear || configuration.canEditKeyboardShortcut {
          let title: LocalizedStringKey = if canClear || workflow.keyboardActivation != nil {
            "Edit Shortcut…"
          } else if workflow.needsConsumingPeekShortcut {
            "Add Peek Shortcut…"
          } else {
            "Add Shortcut…"
          }
          Button(title) { edit(false) }
        }
        if !hasDraft, canClearSequence || configuration.canEditKeyboardSequence {
          let title = canClearSequence ? "Edit Chord Chain…" : "Add Chord Chain…"
          Button(title) { edit(true) }
        }
      }
    }
  }
}
