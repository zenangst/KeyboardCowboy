import SwiftUI

extension MenuBarPathFields {
  @Injectable
  struct MenuBarPathItem: View {
    @Binding var item: Item
    let position: Int
    let canRemove: Bool
    let remove: () -> Void

    var content: some View {
      VStack(alignment: .leading) {
        Text("Menu Item \(position) Primary Title").font(.caption).accessibilityHidden(true)
        HStack {
          TextField(
            "Menu Item \(position) Primary Title", text: $item.name, prompt: Text("Title or Prefix"), axis: .vertical,
          )
          Button(action: remove) { Image(systemName: "minus.circle") }
            .accessibilityLabel("Remove Menu Item \(position)")
            .disabled(!canRemove)
        }
        if item.hasFallback {
          Text("Fallback Title").font(.caption).accessibilityHidden(true)
          HStack {
            TextField(
              "Menu Item \(position) Fallback Title", text: $item.fallbackName,
              prompt: Text("Title or Prefix"), axis: .vertical,
            )
            Button {
              item.hasFallback = false
              item.fallbackName = ""
            } label: {
              Image(systemName: "minus.circle")
            }
            .accessibilityLabel("Remove Fallback for Menu Item \(position)")
          }
        } else {
          Button("Add Fallback") { item.hasFallback = true }
            .accessibilityLabel("Add Fallback for Menu Item \(position)")
        }
      }
      .textFieldStyle(.roundedBorder)
    }
  }
}
