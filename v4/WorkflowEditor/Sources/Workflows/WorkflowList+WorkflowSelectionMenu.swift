import Configuration
import SwiftUI

extension ContentSplit {
  @Injectable
  struct WorkflowSelectionMenu: View {
    let workflows: [ConfigurationDocument.Workflow]
    let destinations: [ConfigurationDocument.Group]
    let perform: (ConfigurationFile.WorkflowSelectionEdit) -> Void

    var content: some View {
      Menu("Move to Group") {
        ForEach(destinations) { group in
          Button(group.name) { perform(.move(to: group.id)) }
        }
      }
      .disabled(destinations.isEmpty)
      Button("Duplicate") { perform(.duplicate) }
      if workflows.contains(where: { !$0.isEnabled }) {
        Button("Enable") { perform(.setEnabled(true)) }
      }
      if workflows.contains(where: \.isEnabled) {
        Button("Disable") { perform(.setEnabled(false)) }
      }
      Divider()
      Button("Delete…", role: .destructive) { perform(.delete) }
    }
  }
}
