import Configuration
import SwiftUI

extension ContentSplit {
  @Injectable
  struct ContentView: View {
    @Environment(EditorConfiguration.self) private var configuration

    var content: some View {
      ScrollView {
        VStack(alignment: .leading) {
          ContentList(configuration.selectedGroup?.workflows) { workflow in
            workflowRow(workflow)
          } noSource: {
            Text("Select a group").foregroundStyle(.secondary)
          } empty: {
            Text("No workflows").foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
      }
      .navigationTitle(configuration.selectedGroup?.name ?? "Workflows")
      .navigationSubtitle("Workflows")
      .toolbar { Toolbar() }
    }

    private func workflowRow(_ workflow: ConfigurationDocument.Workflow) -> some View {
      Button {
        configuration.selectWorkflow(workflow.id)
      } label: {
        HStack {
          Text(workflow.name)
          Spacer()
          if workflow.id == configuration.selectedWorkflowID {
            Image(systemName: "checkmark")
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
  }
}
