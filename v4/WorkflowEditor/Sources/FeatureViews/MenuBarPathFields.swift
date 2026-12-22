import Commands
import SwiftUI

@Injectable
struct MenuBarPathFields: View {
  struct Item: Identifiable {
    let id = UUID()
    var name: String
    var hasFallback = false
    var fallbackName = ""

    init(_ token: Command.MenuBar.Token = .menuItem(name: "")) {
      switch token {
      case let .menuItem(name):
        self.name = name
      case let .menuItems(name, fallbackName):
        self.name = name
        self.fallbackName = fallbackName
        hasFallback = true
      }
    }

    var token: Command.MenuBar.Token {
      hasFallback ? .menuItems(name: name, fallbackName: fallbackName) : .menuItem(name: name)
    }

    var isValid: Bool {
      Command.MenuBar.isValidMenuItemName(name) && (!hasFallback || Command.MenuBar.isValidMenuItemName(fallbackName))
    }
  }

  @Binding var items: [Item]

  var content: some View {
    VStack(alignment: .leading) {
      Text(
        """
        Enter a title or title prefix per level, starting from the menu bar. Add a fallback to match either title at \
        that level.
        """,
      )
      Text("Manual Only. A chosen application must already be frontmost.")
        .padding(.bottom, 4)
      ForEach($items) { $item in
        let id = item.id
        if let index = items.firstIndex(where: { $0.id == id }) {
          VStack(alignment: .leading) {
            Text("Menu Item \(index + 1) Primary Title")
              .font(.caption)
              .accessibilityHidden(true)
            HStack {
              TextField(
                "Menu Item \(index + 1) Primary Title",
                text: $item.name,
                prompt: Text("Title or Prefix"),
                axis: .vertical,
              )
              .textFieldStyle(.roundedBorder)
              Button {
                items.removeAll { $0.id == id }
              } label: {
                Image(systemName: "minus.circle")
              }
              .accessibilityLabel("Remove Menu Item \(index + 1)")
              .disabled(items.count == 1)
            }
            if item.hasFallback {
              Text("Fallback Title")
                .font(.caption)
                .accessibilityHidden(true)
              HStack {
                TextField(
                  "Menu Item \(index + 1) Fallback Title", text: $item.fallbackName, prompt: Text("Title or Prefix"),
                  axis: .vertical,
                )
                .textFieldStyle(.roundedBorder)
                Button {
                  item.hasFallback = false
                  item.fallbackName = ""
                } label: {
                  Image(systemName: "minus.circle")
                }
                .accessibilityLabel("Remove Fallback for Menu Item \(index + 1)")
              }
            } else {
              Button("Add Fallback") { item.hasFallback = true }
                .accessibilityLabel("Add Fallback for Menu Item \(index + 1)")
            }
          }
        }
      }
      Button("Add Menu Item") { items.append(Item()) }
    }
  }
}
