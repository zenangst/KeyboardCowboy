import Commands
import Foundation
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.WindowFocus) -> some View {
    let action: LocalizedStringResource = switch command.kind {
    case .moveFocusToNextWindowOnLeft: "Focus Window to the Left"
    case .moveFocusToNextWindowOnRight: "Focus Window to the Right"
    case .moveFocusToNextWindowUpwards: "Focus Window Above"
    case .moveFocusToNextWindowDownwards: "Focus Window Below"
    case .moveFocusToNextWindowUpperLeftQuarter: "Focus Window in the Top Left Quarter"
    case .moveFocusToNextWindowUpperRightQuarter: "Focus Window in the Top Right Quarter"
    case .moveFocusToNextWindowLowerLeftQuarter: "Focus Window in the Bottom Left Quarter"
    case .moveFocusToNextWindowLowerRightQuarter: "Focus Window in the Bottom Right Quarter"
    case .moveFocusToNextWindowCenter: "Focus Window in the Center"
    case .moveFocusToNextWindowFront: "Next Window of Active App"
    case .moveFocusToPreviousWindowFront: "Previous Window of Active App"
    case .moveFocusToNextWindow: "Next Window in Stage Manager (Unsupported)"
    case .moveFocusToPreviousWindow: "Previous Window in Stage Manager (Unsupported)"
    case .moveFocusToNextWindowGlobal: "Next Window in Space"
    case .moveFocusToPreviousWindowGlobal: "Previous Window in Space"
    case .moveFocusToNextWindowInStack: "Next Window in Stack"
    case .moveFocusToPreviousWindowInStack: "Previous Window in Stack"
    }
    return Text(action)
  }

  func commandDetails(_ command: Command.WindowTiling) -> some View {
    Text(tilingAction(command.kind))
  }

  func commandDetails(_ command: Command.WindowManagement) -> some View {
    let action: LocalizedStringResource = switch command.kind {
    case .center:
      "Center Window"
    case let .fullscreen(padding):
      "Fill Display with \(padding) pt Padding"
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
    VStack {
      Text("Tidy Windows")
      if command.rules.isEmpty {
        Text("No app-specific rules")
      } else {
        let rules = command.rules.map { rule in
          String(localized: "\(rule.bundleIdentifier): \(String(localized: tilingAction(rule.tiling)))")
        }
        Text(verbatim: rules.joined(separator: "\n"))
      }
    }
  }

  func commandDetails(_ command: Command.WindowSystem) -> some View {
    let action: LocalizedStringResource = switch command.kind {
    case .fillAllOpenWindows: "Fill All Open Windows"
    case .minimizeAllOpenWindows: "Minimize All Open Windows"
    }
    return Text(action)
  }

  private func tilingAction(_ kind: Command.WindowTiling.Kind) -> LocalizedStringResource {
    switch kind {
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

  private func directionName(_ direction: Command.WindowManagement.Direction) -> String {
    let name: LocalizedStringResource = switch direction {
    case .topLeading: "Top Left"
    case .top: "Top"
    case .topTrailing: "Top Right"
    case .leading: "Left"
    case .trailing: "Right"
    case .bottomLeading: "Bottom Left"
    case .bottom: "Bottom"
    case .bottomTrailing: "Bottom Right"
    }
    return String(localized: name)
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
