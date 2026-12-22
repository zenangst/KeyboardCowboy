import SwiftUI

extension DetailSplit {
  @Injectable
  struct WorkflowToolbar: View {
    @Environment(EditorConfiguration.self) private var configuration
    @Spacing private var spacing
    let width: CGFloat
    @Binding var rename: EditorConfiguration.RenameDraft?
    let groupTint: Color?
    @ViewBuilder let search: () -> WorkflowSearchField

    var content: some View {
      HStack(spacing: \.large) {
        if let workflow = configuration.selectedWorkflow {
          WorkflowIconStack(commands: workflow.commands)
          Text(workflow.name)
            .font(.headline)
            .lineLimit(1)
            .help(workflow.name)
            .onTapGesture { rename = configuration.renameDraft() }
          if configuration.canRenameWorkflow {
            WorkflowActions(rename: $rename)
          }
          Spacer(minLength: 0)
        }
        search()
        if configuration.selectedWorkflow != nil {
          EnableButton()
            .id(configuration.workflowAddress)
            .tint(groupTint)
        }
      }
      .frame(width: max(0, width - spacing.sheetInset), alignment: .trailing)
    }
  }
}
