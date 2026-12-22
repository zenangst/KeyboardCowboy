import Configuration
import KeyCodeSystem
import SwiftUI

extension ContentSplit {
  @Injectable
  struct WorkflowRow: View {
    let workflow: ConfigurationDocument.Workflow
    let layout: KeyCodeSystem.Layout?
    var status: ShortcutStatus?
    var path: String?

    var content: some View {
      HStack(spacing: \.large) {
        WorkflowIconStack(commands: workflow.commands)
        VStack(alignment: .leading, spacing: \.labelGap) {
          Text(workflow.name)
          if let path {
            Text(path).font(.caption).foregroundStyle(.secondary)
          }
        }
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
    }
  }
}
