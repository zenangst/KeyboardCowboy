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
        .padding(.bottom, \.medium)
      ForEach($items) { $item in
        let id = item.id
        if let index = items.firstIndex(where: { $0.id == id }) {
          MenuBarPathItem(item: $item, position: index + 1, canRemove: items.count > 1) {
            items.removeAll { $0.id == id }
          }
        }
      }
      Button("Add Menu Item") { items.append(Item()) }
    }
  }
}
