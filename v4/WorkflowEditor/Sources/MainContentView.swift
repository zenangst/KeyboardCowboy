import SwiftUI

@Injectable
struct MainContentView: View {
  @State private var configuration = EditorConfiguration()
  @State private var workflowQuery = ""
  @State private var isSearchPresented = false

  var content: some View {
    let query = workflowQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let results = configuration.workflowSearchResults(matching: query)

    NavigationSplitView(sidebar: {
      SidebarSplit.ContentView()
    }, content: {
      if query.isEmpty {
        ContentSplit.ContentView()
      } else {
        ContentSplit.WorkflowSearchResults(results: results, open: open)
      }
    }, detail: {
      DetailSplit.ContentView()
    })
    .searchable(
      text: $workflowQuery, isPresented: $isSearchPresented, placement: .toolbar, prompt: "Search workflows by name",
    )
    .onSubmit(of: .search) {
      if results.count == 1, let result = results.first {
        open(result)
      }
    }
    .tint(configuration.selectedGroup.map { Color(hex: $0.color) })
    .environment(configuration)
    .task { await configuration.watchConfiguration() }
  }

  private func open(_ result: EditorConfiguration.WorkflowSearchResult) {
    guard configuration.selectWorkflowSearchResult(result) else { return }

    workflowQuery = ""
    isSearchPresented = false
  }
}
