import Configuration
import SwiftUI

extension DetailSplit {
  @Injectable
  struct ContentView: View {
    @Environment(EditorConfiguration.self) private var configuration

    var content: some View {
      ScrollView {
        VStack(alignment: .leading) {
          if let workflow = configuration.selectedWorkflow {
            WorkflowName(title: workflow.name)
              .id(configuration.workflowAddress)
            Text(workflow.isEnabled ? "Enabled" : "Disabled").foregroundStyle(.secondary)
            Divider()
            if workflow.commands.isEmpty {
              Text("No commands").foregroundStyle(.secondary)
            }
            ForEach(workflow.commands, content: commandRow)
          } else {
            Text("Select a workflow").foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
      }
    }

    private func commandRow(_ command: ConfigurationDocument.CommandRow) -> some View {
      VStack(alignment: .leading) {
        Text(command.name)
        switch command.content {
        case .windowFocus, .windowTiling, .windowManagement, .windowTidy, .windowSystem, .dismissNotification,
             .inputSource, .open, .application, .appFocus, .text, .shortcut, .script,
             .mouse, .menuBar, .activateLastApplication, .repeatLastWorkflow, .runWorkflow:
          EmptyView()
        case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace:
          Text("Workspace commands are no longer supported. Use macOS Spaces to switch desktops.")
            .foregroundStyle(.secondary)
        case let .uiElement(element):
          switch element.property {
          case .title:
            Text("Press Button with Title “\(element.value)” (Manual Only)").foregroundStyle(.secondary)
          case .identifier:
            Text("Press Button with AX Identifier “\(element.value)” (Manual Only)").foregroundStyle(.secondary)
          }
        case let .keyboardSequence(sequence):
          if !sequence.isValid {
            Text("Invalid keyboard sequence.").foregroundStyle(.secondary)
          }
        case .unsupported:
          Text("Unsupported command: \(command.kind ?? "Unknown")")
            .foregroundStyle(.secondary)
        case let .invalid(message):
          Text(message).foregroundStyle(.secondary)
        }
      }
    }
  }
}
