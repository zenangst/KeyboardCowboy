import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.MenuBar) -> some View {
    let application = command.application.map {
      Text(verbatim: $0.displayName.isEmpty ? $0.bundleIdentifier : $0.displayName)
    } ?? Text("Frontmost Application")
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
    return VStack(alignment: .leading) {
      if command.tokens.isEmpty {
        Text("No menu items")
      } else {
        Text(verbatim: path)
          .commandSummary(lines: 1, label: Text("Menu Path: \(path)"))
          .truncationMode(.middle)
      }
      Text("Application: \(application)")
        .commandSummary(lines: 1)
    }
  }
}
