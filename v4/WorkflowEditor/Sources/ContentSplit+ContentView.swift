import Configuration
import KeyCodeSystem
import SwiftUI

extension ContentSplit {
  @Injectable
  struct ContentView: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var layout: KeyCodeSystem.Layout?

    var content: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          AddWorkflow()
            .id(GroupSelection(
              configurationID: configuration.selectedConfigurationID,
              groupID: configuration.selectedGroupID,
            ))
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
      .onAppear { layout = try? KeyCodeSystem.Layout.current() }
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        layout = try? KeyCodeSystem.Layout.current()
      }
    }

    private struct GroupSelection: Hashable {
      let configurationID: String?
      let groupID: String?
    }

    private func workflowRow(_ workflow: ConfigurationDocument.Workflow) -> some View {
      let isSelected = workflow.id == configuration.selectedWorkflowID
      let activation = workflow.keyboardActivation ?? workflow.keyboardModeActivation
      let status = if activation != nil || workflow.keyboardSequenceActivation != nil {
        configuration.keyboardShortcutStatus(for: workflow)
      } else {
        nil as String?
      }

      return Button {
        configuration.selectWorkflow(workflow.id)
      } label: {
        HStack {
          Text(workflow.name)
          Spacer()
          VStack(alignment: .trailing, spacing: 3) {
            if let activation {
              EditorShortcutBadge(activation: activation, layout: layout)
            }
            if !workflow.isEnabled {
              Text("Disabled").font(.caption2).foregroundStyle(.secondary)
            }
            if let status {
              Text(status)
                .font(.caption2)
                .foregroundStyle(.orange)
                .lineLimit(1)
                .help(status)
            }
          }
          if isSelected {
            Image(systemName: "checkmark")
              .accessibilityHidden(true)
          }
        }
        .padding(6)
        .background(isSelected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
  }
}
