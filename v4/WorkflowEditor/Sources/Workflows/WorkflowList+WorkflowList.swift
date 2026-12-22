import Configuration
import SwiftUI

extension ContentSplit {
  @Injectable
  struct WorkflowList: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var moveError: String?

    var content: some View {
      VStack(spacing: \.medium) {
        Text("Workflows")
          .font(.headline)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, \.large)
        if let group = configuration.selectedGroup, !group.workflows.isEmpty {
          ScrollViewReader { proxy in
            WorkflowRows(group: group, moveError: $moveError)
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
      .alert("Couldn’t reorder workflows", isPresented: Binding(
        get: { moveError != nil }, set: { if !$0 { moveError = nil } },
      )) {
        Button("OK") {}
      } message: { Text(moveError ?? "") }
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
