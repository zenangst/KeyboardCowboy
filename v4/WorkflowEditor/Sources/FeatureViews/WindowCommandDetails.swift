import Commands
import Foundation
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.WindowFocus) -> some View {
    Text(command.kind.focusLabel)
  }

  func commandDetails(_ command: Command.WindowTiling) -> some View {
    Text(command.kind.tilingLabel)
  }

  func commandDetails(_ command: Command.WindowManagement) -> some View {
    let action: LocalizedStringResource = switch command.kind {
    case .center:
      "Center Window"
    case let .fullscreen(padding):
      "Fill Usable Display with \(padding) pt Padding"
    case let .move(distance, direction, padding, constrained):
      "Move Window: \(directionName(direction)), \(distance) pt · \(screenConstraint(constrained, padding: padding))"
    case let .increaseSize(distance, direction, padding, constrained):
      "Grow Window: \(directionName(direction)), \(distance) pt · \(screenConstraint(constrained, padding: padding))"
    case let .decreaseSize(distance, direction, constrained):
      "Shrink Window: \(directionName(direction)), \(distance) pt · \(screenConstraint(constrained))"
    case let .anchor(position, padding):
      "Anchor Window: \(directionName(position)), \(padding) pt Padding"
    case .moveToNextDisplay(mode: .center):
      "Move Window to Next Display and Center It"
    case .moveToNextDisplay(mode: .relative):
      "Move Window to Next Display and Keep Relative Position"
    }
    return Text(action)
  }

  func commandDetails(_ command: Command.WindowTidy) -> some View {
    VStack(alignment: .leading) {
      Text("Tidy Windows")
      if command.rules.isEmpty {
        Text("No app-specific rules")
      } else {
        let rules = command.rules.map { rule in
          String(localized: "\(rule.bundleIdentifier): \(String(localized: rule.tiling.tilingLabel))")
        }
        Text(verbatim: rules.joined(separator: "\n"))
          .commandSummary()
      }
    }
  }

  func commandDetails(_ command: Command.WindowSystem) -> some View {
    VStack(alignment: .leading) {
      Text(command.kind.actionLabel)
      Text(command.kind.scopeDescription)
    }
  }

  private func directionName(_ direction: Command.WindowManagement.Direction) -> String {
    String(localized: direction.windowManagementLabel)
  }

  private func screenConstraint(_ constrained: Bool, padding: Int? = nil) -> String {
    if let padding {
      return constrained
        ? String(localized: "Constrained to Display with \(padding) pt Padding")
        : String(localized: "Unconstrained (\(padding) pt Padding Inactive)")
    }
    return constrained ? String(localized: "Constrained to Display") : String(localized: "Unconstrained")
  }
}

extension Command.WindowManagement.Direction {
  var windowManagementLabel: LocalizedStringResource {
    switch self {
    case .topLeading: "Top Left"
    case .top: "Top"
    case .topTrailing: "Top Right"
    case .leading: "Left"
    case .trailing: "Right"
    case .bottomLeading: "Bottom Left"
    case .bottom: "Bottom"
    case .bottomTrailing: "Bottom Right"
    }
  }
}

extension Command.WindowTiling.Kind {
  var tilingLabel: LocalizedStringResource {
    switch self {
    case .left: "Tile Left"
    case .right: "Tile Right"
    case .top: "Tile Top"
    case .bottom: "Tile Bottom"
    case .topLeft: "Tile Top Left"
    case .topRight: "Tile Top Right"
    case .bottomLeft: "Tile Bottom Left"
    case .bottomRight: "Tile Bottom Right"
    case .center: "Center Window"
    case .fill: "Fill Display"
    case .zoom: "Zoom Window"
    case .previousSize: "Return to Previous Size"
    case .arrangeLeftRight: "Arrange Left & Right"
    case .arrangeRightLeft: "Arrange Right & Left"
    case .arrangeTopBottom: "Arrange Top & Bottom"
    case .arrangeBottomTop: "Arrange Bottom & Top"
    case .arrangeLeftQuarters: "Arrange Left & Quarters"
    case .arrangeRightQuarters: "Arrange Right & Quarters"
    case .arrangeTopQuarters: "Arrange Top & Quarters"
    case .arrangeBottomQuarters: "Arrange Bottom & Quarters"
    case .arrangeDynamicQuarters: "Arrange in Dynamic Quarters"
    case .arrangeQuarters: "Arrange in Quarters"
    }
  }
}
