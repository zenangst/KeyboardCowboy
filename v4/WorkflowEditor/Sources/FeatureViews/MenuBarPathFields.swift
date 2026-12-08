import SwiftUI

struct MenuBarPathFields: View {
  struct Item: Identifiable {
    let id = UUID()
    var name = ""
  }

  @Binding var items: [Item]

  var body: some View {
    VStack(alignment: .leading) {
      Text("Enter one title or title prefix per level, starting from the menu bar.")
      Text("Manual Only. A chosen application must already be frontmost.")
        .padding(.bottom, 4)
      ForEach($items) { $item in
        let id = item.id
        if let index = items.firstIndex(where: { $0.id == id }) {
          HStack {
            TextField("Menu Item \(index + 1)", text: $item.name, axis: .vertical)
              .textFieldStyle(.roundedBorder)
            Button {
              items.removeAll { $0.id == id }
            } label: {
              Image(systemName: "minus.circle")
            }
            .accessibilityLabel("Remove Menu Item \(index + 1)")
            .disabled(items.count == 1)
          }
        }
      }
      Button("Add Menu Item") { items.append(Item()) }
    }
  }
}
