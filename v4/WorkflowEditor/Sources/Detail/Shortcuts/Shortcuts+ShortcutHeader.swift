import Configuration
import KeyCodeSystem
import SwiftUI

extension DetailSplit {
  @Injectable
  struct ShortcutHeader: View {
    @Environment(EditorConfiguration.self) private var configuration

    let workflow: ConfigurationDocument.Workflow
    let shortcuts: ShortcutPresentation?
    let layout: KeyCodeSystem.Layout?
    let hasDraft: Bool
    let edit: (Bool) -> Void

    var content: some View {
      let bindingChords = shortcuts?.bindingChords
      let hasSavedEditableChord = shortcuts?.editableChord != nil
      let canClearShortcut = shortcuts?.canClearShortcut == true
      let canClearSequence = shortcuts?.canClearSequence == true
      let offersShortcut = canClearShortcut || shortcuts?.canEditShortcut == true
      let offersSequence = canClearSequence || shortcuts?.canEditSequence == true
      HStack {
        Label("Keyboard Shortcut", systemImage: "keyboard")
        let isTypedBinding = workflow.keyboardBinding != nil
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
        } else if let bindingChords {
          Text(
            bindingChords.count > 1 ? "Chord Chain" :
              workflow.editableBindingChords == nil ? "Unreviewed Binding" : "Reviewed Binding",
          )
          .foregroundStyle(.secondary)
        } else if let savedShortcut = LegacyShortcutSummary(workflow: workflow)?.text {
          Text(savedShortcut).foregroundStyle(.secondary)
        } else if isTypedBinding {
          Text("Saved Binding").foregroundStyle(.secondary)
        } else if shortcuts != nil {
          Text("None").foregroundStyle(.secondary)
        }
        if shortcuts == nil {
          Text("Checking shortcut…").foregroundStyle(.secondary)
        }
        if !hasDraft, (bindingChords?.count ?? 0) <= 1, offersShortcut {
          let title: LocalizedStringKey = if canClearShortcut, shortcuts?.canEditShortcut != true {
            "Shortcut Options…"
          } else if saved || canClearShortcut {
            "Edit Shortcut…"
          } else if workflow.needsConsumingPeekShortcut {
            "Add Peek Shortcut…"
          } else {
            "Add Shortcut…"
          }
          Button(title) { edit(false) }
        }
        if !hasDraft, (bindingChords?.count ?? 0) != 1, offersSequence {
          let title: LocalizedStringKey = if canClearSequence, shortcuts?.canEditSequence != true {
            "Chord Chain Options…"
          } else if shortcuts?.wildcardPrefix != nil {
            "Edit Fixed Chords…"
          } else {
            isTypedBinding || canClearSequence ? "Edit Chord Chain…" : "Add Chord Chain…"
          }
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
