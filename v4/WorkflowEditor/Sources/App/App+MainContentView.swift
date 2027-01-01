import SwiftUI

@Injectable
struct MainContentView: View {
  @State private var configuration: EditorConfiguration
  private let watchesConfiguration: Bool
  @State private var columns: NavigationSplitViewVisibility = .all
  @State private var workflowQuery = ""
  @State private var searchExpanded = false
  @State private var rename: EditorConfiguration.RenameDraft?

  init(configuration: EditorConfiguration? = nil) {
    _configuration = State(initialValue: configuration ?? EditorConfiguration(selectionDefaults: .standard))
    watchesConfiguration = configuration == nil
  }

  var content: some View {
    let query = workflowQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let results = configuration.workflowSearchResults(matching: query)
    let groupTint = configuration.selectedGroup.map { Color(hex: $0.color) }

    let split = NavigationSplitView(columnVisibility: $columns, sidebar: {
      SidebarSplit.SidebarContentView(showsAddGroup: columns == .all)
        .toolbar(removing: .sidebarToggle)
    }, content: {
      Group {
        if query.isEmpty {
          ContentSplit.WorkflowList()
            .toolbarFade()
            .tint(groupTint)
        } else {
          ContentSplit.WorkflowSearchResults(results: results, open: open)
            .toolbarFade()
        }
      }
      .toolbar {
        ToolbarItem(placement: .navigation) {
          HStack(spacing: \.large) {
            sidebarToggle
            if query.isEmpty {
              ContentSplit.AddWorkflow()
                .id(GroupSelection(
                  configurationID: configuration.selectedConfigurationID,
                  groupID: configuration.selectedGroupID,
                ))
                .tint(nil)
            }
            if #available(macOS 26, *) {
              let title = query.isEmpty ? configuration.selectedGroup?.name ?? "Workflows" : "Workflow Search"
              Text(title)
                .font(.headline)
                .lineLimit(1)
                .help(title)
            }
          }
        }
        .hideSharedBackground()
      }
    }, detail: {
      DetailSplit.WorkflowDetail(rename: $rename)
        .tint(groupTint)
        .modifier(DetailSplit.WorkflowToolbar(rename: $rename, groupTint: groupTint) {
          WorkflowSearchField(query: $workflowQuery, expanded: $searchExpanded) {
            if results.count == 1, let result = results.first {
              open(result)
            }
          }
        })
    })
    .toolbarBackground(.hidden, for: .windowToolbar)
    .environment(configuration)
    .task {
      if watchesConfiguration {
        await configuration.watchConfiguration()
      }
    }

    if #available(macOS 26, *) {
      // The default title reserves width past the workflow column even when its text fits.
      split.toolbar(removing: .title)
    } else {
      split
    }
  }

  private var sidebarToggle: some View {
    let title: LocalizedStringKey = columns == .all ? "Hide Sidebar" : "Show Sidebar"
    return Button(title, systemImage: "sidebar.left") {
      withAnimation { columns = columns == .all ? .doubleColumn : .all }
    }
    .buttonStyle(EditorButtonStyle(toolbar: true))
    .labelStyle(.iconOnly)
    .help(title)
  }

  private struct GroupSelection: Hashable {
    let configurationID: String?
    let groupID: String?
  }

  private func open(_ result: EditorConfiguration.WorkflowSearchResult) {
    guard configuration.selectWorkflowSearchResult(result) else { return }

    workflowQuery = ""
    searchExpanded = false
  }
}
