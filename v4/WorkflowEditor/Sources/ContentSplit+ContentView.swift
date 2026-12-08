import Configuration
import KeyCodeSystem
import SwiftUI

extension ContentSplit {
  @Injectable
  struct ContentView: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var layout: KeyCodeSystem.Layout?

    var content: some View {
      VStack {
        AddWorkflow()
          .id(GroupSelection(
            configurationID: configuration.selectedConfigurationID,
            groupID: configuration.selectedGroupID,
          ))
        ScrollableList(configuration.selectedGroup?.workflows) { workflow in
          workflowRow(workflow)
        } noSource: {
          Spacer()
          Text("Select a group")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
          Spacer()
        } empty: {
          Spacer()
          Text("No workflows")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
          Spacer()
        }
      }
      .surface()
      .frame(maxWidth: .infinity, alignment: .leading)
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

      let groupColor = if let hex = configuration.selectedGroup?.color {
        Color(hex: hex)
      } else {
        Color.accentColor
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
        }
        .frame(height: 36)
        .padding(.vertical, \.small)
        .padding(.horizontal, \.medium)
        .background(isSelected ? groupColor.opacity(0.18) : .clear)
        .cornerRadius()
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
  }
}
