import Configuration
import KeyCodeSystem
import SwiftUI

extension ContentSplit {
  @Injectable
  struct WorkflowShortcut: View {
    let workflow: ConfigurationDocument.Workflow
    let layout: KeyCodeSystem.Layout?
    let warning: ShortcutStatus?

    var content: some View {
      VStack(alignment: .trailing, spacing: \.small) {
        if let activation = workflow.keyboardActivation ?? workflow.keyboardModeActivation {
          EditorShortcutBadge(activation: activation, layout: layout)
        }
        if !workflow.isEnabled {
          Text("Disabled").font(.caption2).foregroundStyle(.secondary)
        }
        if let warning { ShortcutWarning(status: warning) }
      }
    }
  }
}
