import Configuration
import KeyCodeSystem
import SwiftUI

extension ContentSplit {
  @Injectable
  struct WorkflowSearchResults: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var layout: KeyCodeSystem.Layout?
    let results: [EditorConfiguration.WorkflowSearchResult]
    let open: (EditorConfiguration.WorkflowSearchResult) -> Void

    var content: some View {
      Group {
        if results.isEmpty {
          ContentUnavailableView("No Matching Workflows", systemImage: "magnifyingglass")
        } else {
          List(results) { result in
            Button {
              open(result)
            } label: {
              WorkflowRow(
                workflow: result.workflow,
                layout: layout,
                status: configuration.keyboardShortcutStatus(for: result.workflow),
                path: "\(result.configurationName) › \(result.groupName)",
              )
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
          }
          .listStyle(.plain)
          .onAppear { layout = try? KeyCodeSystem.Layout.current() }
          .onReceive(
            DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged),
          ) { _ in
            layout = try? KeyCodeSystem.Layout.current()
          }
        }
      }
      .navigationTitle("Workflow Search")
    }
  }
}
