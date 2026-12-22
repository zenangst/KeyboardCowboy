import SwiftUI

@Injectable
struct MainContentView: View {
  @State private var configuration = EditorConfiguration()
  @State private var workflowQuery = ""
  @State private var isSearchPresented = false

  var content: some View {
    let query = workflowQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let results = configuration.workflowSearchResults(matching: query)
    let groupTint = configuration.selectedGroup.map { Color(hex: $0.color) }

    NavigationSplitView(sidebar: {
      SidebarSplit.ContentView()
    }, content: {
      if query.isEmpty {
        ContentSplit.ContentView()
          .tint(groupTint)
      } else {
        ContentSplit.WorkflowSearchResults(results: results, open: open)
      }
    }, detail: {
      DetailSplit.ContentView()
        .tint(groupTint)
    })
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
