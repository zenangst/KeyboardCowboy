import Configuration
import SwiftUI

extension ContentSplit {
  @Injectable
  struct WorkflowList: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var editError: String?

    var content: some View {
      VStack(spacing: \.medium) {
        if let group = configuration.selectedGroup, !group.workflows.isEmpty {
          ScrollViewReader { proxy in
            WorkflowRows(group: group, editError: $editError)
              .onAppear {
                if let id = configuration.selectedWorkflowID { proxy.scrollTo(id) }
              }
          }
        } else {
          Text(configuration.selectedGroup == nil ? "Select a group" : "No workflows")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .alert("Couldn’t update workflows", isPresented: Binding(
        get: { editError != nil }, set: { if !$0 { editError = nil } },
      )) {
        Button("OK") {}
      } message: { Text(editError ?? "") }
      .frame(maxWidth: .infinity, alignment: .leading)
      .navigationTitle(configuration.selectedGroup?.name ?? "Workflows")
      .toolbar {
        ToolbarItem(placement: .navigation) {
          AddWorkflow()
            .id(GroupSelection(
              configurationID: configuration.selectedConfigurationID,
              groupID: configuration.selectedGroupID,
            ))
            .tint(nil)
        }
        .hideSharedBackground()
      }
    }

    private struct GroupSelection: Hashable {
      let configurationID: String?
      let groupID: String?
    }
  }
}
