import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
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

  func commandDetails(_ command: Command.AppFocus) -> some View {
    VStack {
      switch command.target {
      case .current:
        Text("Focus Current Application")
        if command.createNewWindow ?? true {
          Text("Request a new window")
        }
      case .previous:
        Text("Focus Previous Application")
      case let .application(bundleIdentifier):
        Text("Focus \(bundleIdentifier)")
      }
      if command.hideOtherApps == true {
        Text("Hide other apps")
      }
      if let tiling = command.tiling {
        Text("Tiling: \(Text(tiling.title))")
      }
    }
  }
}

extension Command.AppFocus.Tiling {
  var title: LocalizedStringKey {
    switch self {
    case .fill: "Fill"
    case .center: "Center"
    case .arrangeLeftRight: "Arrange Left–Right"
    case .arrangeRightLeft: "Arrange Right–Left"
    case .arrangeTopBottom: "Arrange Top–Bottom"
    case .arrangeBottomTop: "Arrange Bottom–Top"
    case .arrangeLeftQuarters: "Arrange Left Quarters"
    case .arrangeRightQuarters: "Arrange Right Quarters"
    case .arrangeTopQuarters: "Arrange Top Quarters"
    case .arrangeBottomQuarters: "Arrange Bottom Quarters"
    case .arrangeQuarters: "Arrange Quarters"
    case .arrangeDynamicQuarters: "Arrange Dynamic Quarters"
    }
  }
}
