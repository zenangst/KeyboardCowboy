import SwiftUI

extension ContentSplit {
  @Injectable
  struct WorkflowSearchResults: View {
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
              VStack(alignment: .leading, spacing: \.labelGap) {
                Text(result.name)
                Text("\(result.configurationName) › \(result.groupName)")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(result.name), \(result.configurationName), \(result.groupName)")
          }
          .listStyle(.plain)
        }
      }
      .navigationTitle("Workflow Search")
    }
  }
}
