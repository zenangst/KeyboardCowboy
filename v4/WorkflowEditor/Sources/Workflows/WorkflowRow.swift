import Configuration
import KeyCodeSystem
import SwiftUI

extension ContentSplit {
  @Injectable
  struct WorkflowRow: View {
    @Environment(EditorConfiguration.self) private var configuration
    let workflow: ConfigurationDocument.Workflow
    let layout: KeyCodeSystem.Layout?
    let focused: Bool

    var content: some View {
      let status = configuration.keyboardShortcutStatus(for: workflow)
      HStack(spacing: \.large) {
        WorkflowIconStack(commands: workflow.commands)
        Text(workflow.name)
        Spacer()
        switch status {
        case .pendingReview:
          Image(systemName: "clock.badge.exclamationmark")
            .foregroundStyle(.orange)
            .accessibilityLabel(ShortcutStatus.pendingReview.message)
            .help(ShortcutStatus.pendingReview.message)
          WorkflowShortcut(workflow: workflow, layout: layout, warning: nil)
        default:
          WorkflowShortcut(workflow: workflow, layout: layout, warning: status)
        }
      }
      .padding(.vertical, \.large)
      .padding(.horizontal, \.small)
      .editorListRow(selected: configuration.selectedWorkflowIDs.contains(workflow.id), focused: focused)
    }
  }
}
