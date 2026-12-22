import Bonzai
import SwiftUI

@Injectable
struct WorkflowSearchField: View {
  @Brand private var brand
  @Binding var query: String
  @Binding var expanded: Bool
  @FocusState private var focused: Bool
  let submit: () -> Void

  var content: some View {
    let shape = RoundedRectangle(cornerRadius: brand.cornerRadius.medium, style: .continuous)
    HStack(spacing: \.controlGap) {
      Button("Find Workflow", systemImage: "magnifyingglass") { expanded = true }
        .keyboardShortcut("f", modifiers: .command)
        .help(query.isEmpty ? "Find Workflow" : "Search: \(query)")
      if expanded {
        TextField(
          "Search workflows by name", text: $query,
          prompt: Text("Search workflows by name").foregroundColor(.secondary),
        )
        .textFieldStyle(.plain)
        .focused($focused)
        .task {
          await Task.yield()
          focused = true
        }
        .onChange(of: focused) { _, value in expanded = value }
        .onSubmit(submit)
        .onExitCommand {
          query = ""
          expanded = false
        }
        if !query.isEmpty {
          Button("Clear Search", systemImage: "xmark.circle.fill") {
            query = ""
            focused = true
          }
        }
      }
    }
    .font(.system(.body, design: .rounded, weight: .medium))
    .buttonStyle(.plain)
    .labelStyle(.iconOnly)
    .padding(.horizontal, \.large)
    .padding(.vertical, \.controlGap)
    .frame(
      minWidth: expanded ? brand.searchFieldWidth.lowerBound : nil,
      idealWidth: expanded ? brand.preferredSearchFieldWidth : nil,
      maxWidth: expanded ? brand.searchFieldWidth.upperBound : nil,
    )
    .background(.thinMaterial, in: shape)
    .overlay {
      shape.strokeBorder(focused ? Color.accentColor : .primary.opacity(0.15))
        .allowsHitTesting(false)
    }
  }
}
