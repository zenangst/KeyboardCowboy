import Configuration
import KeyCodeSystem
import SwiftUI

extension DetailSplit {
  @Injectable
  struct ShortcutHeader: View {
    @Environment(EditorConfiguration.self) private var configuration

    let workflow: ConfigurationDocument.Workflow
    let bindingChords: [ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord]?
    let layout: KeyCodeSystem.Layout?
    let hasDraft: Bool
    let canClear: Bool
    let canClearSequence: Bool
    let hasSavedEditableChord: Bool
    let edit: (Bool) -> Void

    var content: some View {
      HStack {
        Label("Keyboard Shortcut", systemImage: "keyboard")
        let isTypedBinding = bindingChords != nil
        let saved = isTypedBinding || hasSavedEditableChord ||
          workflow.keyboardActivation != nil || workflow.keyboardModeActivation != nil
        let status = configuration.keyboardShortcutStatus(for: workflow, hasSavedEditableChord: hasSavedEditableChord)
        if saved || status != nil {
          InfoButton(
            title: "Keyboard shortcut status",
            message: saved ? String(localized: "Saved in configuration. Live activation is not verified here.") : "",
            style: infoStyle(status), warning: status?.message,
          )
        }
        Spacer()
        if let activation = workflow.keyboardActivation ?? workflow.keyboardModeActivation {
          EditorShortcutBadge(activation: activation, layout: layout)
        } else if workflow.keyboardSequenceActivation != nil {
          Text("Chord Chain").foregroundStyle(.secondary)
        } else if isTypedBinding {
          Text(
            (bindingChords?.count ?? 0) > 1 ? "Chord Chain" :
              workflow.editableBindingChords == nil ? "Unreviewed Binding" : "Reviewed Binding",
          )
          .foregroundStyle(.secondary)
        } else if let savedShortcut = LegacyShortcutSummary(workflow: workflow)?.text {
          Text(savedShortcut).foregroundStyle(.secondary)
        } else {
          Text("None").foregroundStyle(.secondary)
        }
        if !hasDraft, (bindingChords?.count ?? 0) <= 1,
           canClear || configuration.canEditKeyboardShortcut {
          let title: LocalizedStringKey = if saved || canClear {
            "Edit Shortcut…"
          } else if workflow.needsConsumingPeekShortcut {
            "Add Peek Shortcut…"
          } else {
            "Add Shortcut…"
          }
          Button(title) { edit(false) }
        }
        if !hasDraft, (bindingChords?.count ?? 0) != 1,
           canClearSequence || configuration.canEditKeyboardSequence {
          let title = isTypedBinding || canClearSequence ? "Edit Chord Chain…" : "Add Chord Chain…"
          Button(title) { edit(true) }
        }
      }
    }

    private func infoStyle(_ status: ShortcutStatus?) -> AnyShapeStyle {
      switch status {
      case .pendingReview: AnyShapeStyle(.orange)
      case .unavailableShortcut, .unavailableSequence: AnyShapeStyle(.tint)
      case .readOnly, nil: AnyShapeStyle(.secondary)
      }
    }
  }
}
