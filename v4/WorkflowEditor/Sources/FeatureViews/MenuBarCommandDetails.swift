import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.MenuBar) -> some View {
    let application = command.application.map { Text($0.displayName) } ?? Text("Frontmost Application")
    let path = command.tokens
      .map { token -> String in
        switch token {
        case let .menuItem(name):
          name
        case let .menuItems(name, fallbackName):
          String(localized: "\(name) (fallback: \(fallbackName))")
        }
      }
      .joined(separator: " › ")
    let menuPath = command.tokens.isEmpty ? Text("No menu items") : Text(path)

    return VStack {
      Text("Application: \(application)")
      Text("Menu Path: \(menuPath)")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
