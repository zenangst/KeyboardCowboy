import Bonzai
import SwiftUI

@Injectable
struct WorkflowSearchField: View {
  @Brand private var brand
  @Binding var query: String
  let focused: FocusState<Bool>.Binding
  let submit: () -> Void

  var content: some View {
    let shape = RoundedRectangle(cornerRadius: brand.cornerRadius.medium, style: .continuous)
    HStack(spacing: \.controlGap) {
      Button("Find Workflow", systemImage: "magnifyingglass") { focused.wrappedValue = true }
        .keyboardShortcut("f", modifiers: .command)
        .help("Find Workflow")
      TextField(
        "Search workflows by name", text: $query, prompt: Text("Search workflows by name").foregroundColor(.secondary),
      )
      .textFieldStyle(.plain)
      .focused(focused)
      .onSubmit(submit)
      .onExitCommand {
        query = ""
        focused.wrappedValue = false
      }
      if !query.isEmpty {
        Button("Clear Search", systemImage: "xmark.circle.fill") {
          query = ""
          focused.wrappedValue = true
        }
      }
    }
    .font(.system(.body, design: .rounded, weight: .medium))
    .buttonStyle(.plain)
    .labelStyle(.iconOnly)
    .padding(.horizontal, \.large)
    .padding(.vertical, \.controlGap)
    .frame(
      minWidth: brand.searchFieldWidth.lowerBound, idealWidth: brand.preferredSearchFieldWidth,
      maxWidth: brand.searchFieldWidth.upperBound,
    )
    .background(.thinMaterial, in: shape)
    .overlay {
      shape.strokeBorder(focused.wrappedValue ? Color.accentColor : .primary.opacity(0.15))
        .allowsHitTesting(false)
    }
  }
}
