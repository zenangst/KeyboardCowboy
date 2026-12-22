import SwiftUI

@Injectable
struct MainContentView: View {
  @State private var configuration = EditorConfiguration(selectionDefaults: .standard)
  @State private var columns: NavigationSplitViewVisibility = .all
  @State private var workflowQuery = ""
  @FocusState private var searchFocused: Bool

  var content: some View {
    let query = workflowQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let results = configuration.workflowSearchResults(matching: query)
    let groupTint = configuration.selectedGroup.map { Color(hex: $0.color) }

    NavigationSplitView(columnVisibility: $columns, sidebar: {
      SidebarSplit.SidebarContentView()
        .toolbar(removing: .sidebarToggle)
    }, content: {
      if query.isEmpty {
        ContentSplit.WorkflowList()
          .toolbarFade()
          .tint(groupTint)
      } else {
        ContentSplit.WorkflowSearchResults(results: results, open: open)
          .toolbarFade()
      }
    }, detail: {
      DetailSplit.WorkflowDetail()
        .tint(groupTint)
    })
    .toolbar {
      ToolbarItem(placement: .navigation) {
        let title: LocalizedStringKey = columns == .all ? "Hide Sidebar" : "Show Sidebar"
        Button(title, systemImage: "sidebar.left") {
          withAnimation { columns = columns == .all ? .doubleColumn : .all }
        }
        .buttonStyle(EditorButtonStyle(toolbar: true))
        .labelStyle(.iconOnly)
        .help(title)
      }
      .hideSharedBackground()
      ToolbarItem(placement: .primaryAction) {
        WorkflowSearchField(query: $workflowQuery, focused: $searchFocused) {
          if results.count == 1, let result = results.first {
            open(result)
          }
        }
      }
      .hideSharedBackground()
    }
    .toolbarBackground(.hidden, for: .windowToolbar)
    .environment(configuration)
    .task { await configuration.watchConfiguration() }
  }

  private func open(_ result: EditorConfiguration.WorkflowSearchResult) {
    guard configuration.selectWorkflowSearchResult(result) else { return }

    workflowQuery = ""
    searchFocused = false
  }
}
