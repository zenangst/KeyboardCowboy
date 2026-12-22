import SwiftUI

@Injectable
struct MainContentView: View {
  @State private var configuration = EditorConfiguration(selectionDefaults: .standard)
  @State private var columns: NavigationSplitViewVisibility = .all
  @State private var workflowQuery = ""
  @State private var isSearchPresented = false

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
          .tint(groupTint)
      } else {
        ContentSplit.WorkflowSearchResults(results: results, open: open)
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
    }
    .toolbarBackground(.hidden, for: .windowToolbar)
    .searchable(
      text: $workflowQuery, isPresented: $isSearchPresented, placement: .toolbar, prompt: "Search workflows by name",
    )
    .onSubmit(of: .search) {
      if results.count == 1, let result = results.first {
        open(result)
      }
    }
    .environment(configuration)
    .task { await configuration.watchConfiguration() }
  }

  private func open(_ result: EditorConfiguration.WorkflowSearchResult) {
    guard configuration.selectWorkflowSearchResult(result) else { return }

    workflowQuery = ""
    isSearchPresented = false
  }
}
