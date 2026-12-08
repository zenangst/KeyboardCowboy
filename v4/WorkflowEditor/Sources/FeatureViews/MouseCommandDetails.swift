import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.Mouse) -> some View {
    let (action, anchor): (Text, Command.Mouse.Anchor) = switch command.kind {
    case let .click(.focused(anchor)): (Text("Left Click"), anchor)
    case let .doubleClick(.focused(anchor)): (Text("Double-Click (Left Button)"), anchor)
    case let .rightClick(.focused(anchor)): (Text("Right Click"), anchor)
    }

    let position = switch anchor {
    case .topLeading: Text("Top Left")
    case .top: Text("Top Center")
    case .topTrailing: Text("Top Right")
    case .leading: Text("Center Left")
    case .center: Text("Center")
    case .trailing: Text("Center Right")
    case .bottomLeading: Text("Bottom Left")
    case .bottom: Text("Bottom Center")
    case .bottomTrailing: Text("Bottom Right")
    case let .custom(x, y): Text("Screen Coordinates (X: \(x), Y: \(y))")
    }

    return Text("\(action) • Focused Target • \(position)")
  }
}
