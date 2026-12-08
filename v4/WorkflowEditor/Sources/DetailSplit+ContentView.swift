import Configuration
import SwiftUI

extension DetailSplit {
  @Injectable
  struct ContentView: View {
    @Environment(EditorConfiguration.self) private var configuration

    var content: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if let workflow = configuration.selectedWorkflow {
            workflowDetail(workflow)
              .id(configuration.workflowAddress)
          } else {
            Text("Select a workflow").foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
      }
    }

    private func workflowDetail(_ workflow: ConfigurationDocument.Workflow) -> some View {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .top, spacing: 12) {
          WorkflowName(title: workflow.name)
          Spacer()
          EnableButton()
        }
        ShortcutRow(workflow: workflow)
        Divider()
        CommandsSection(commands: workflow.commands)
      }
    }
  }
}
