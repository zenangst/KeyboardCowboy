import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.Mouse) -> some View {
    let (action, anchor): (Text, Command.Mouse.Anchor) = switch command.kind {
    case let .click(.focused(anchor)): (Text("Left Click"), anchor)
    case let .doubleClick(.focused(anchor)): (Text("Double-Click (Left Button)"), anchor)
    case let .rightClick(.focused(anchor)): (Text("Right Click"), anchor)
    }

    return Text("\(action) • Focused Target • \(Text(anchor.mousePositionLabel))")
  }
}

extension Command.Mouse.Anchor {
  var mousePositionLabel: LocalizedStringResource {
    switch self {
    case .topLeading: "Top Left"
    case .top: "Top Center"
    case .topTrailing: "Top Right"
    case .leading: "Center Left"
    case .center: "Center"
    case .trailing: "Center Right"
    case .bottomLeading: "Bottom Left"
    case .bottom: "Bottom Center"
    case .bottomTrailing: "Bottom Right"
    case let .custom(x, y): "Screen Coordinates (X: \(x), Y: \(y))"
    }
  }
}
