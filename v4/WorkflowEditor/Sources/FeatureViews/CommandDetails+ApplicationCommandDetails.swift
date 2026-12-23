import Commands
import SwiftUI

extension DetailSplit.CommandDetails {
  func commandDetails(_ command: Command.Application) -> some View {
    let action: LocalizedStringKey = switch command.action {
    case .open: "Open"
    case .close: "Close"
    case .hide: "Hide"
    case .unhide: "Unhide"
    case .peek: "Peek"
    }
    let target = command.application.displayName.isEmpty
      ? command.application.bundleIdentifier
      : command.application.displayName

    return VStack(alignment: .leading) {
      Text("\(Text(action)) \(target)")
        .commandSummary(lines: 1)
      if command.action == .peek {
        Text("Keyboard only · Requires a saved shortcut that consumes input")
      }
      ForEach(Command.Application.Modifier.allCases.filter { command.modifiers.contains($0) }, id: \.self) {
        Text($0.displayValue)
      }
    }
  }
}
