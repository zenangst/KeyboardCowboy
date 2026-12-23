import Commands
import SwiftUI

extension DetailSplit.CommandDetails {
  func commandDetails(_ command: Command.UIElement) -> some View {
    let context = manualChain ? "Manual Only, Same Focused Window" : standalone ? "Standalone" : "Workflow Step"
    let role: LocalizedStringKey = switch command.role {
    case .button: "Button"
    case .radioButton: "Radio Button"
    case .popUpButton: "Pop-Up Button"
    case .menuButton: "Menu Button"
    case .staticText: "Static Text"
    case .wildcard: "Unique Button (Wildcard Match)"
    }
    return switch command.property {
    case .title:
      Text("Press \(Text(role)) with Title “\(command.value)” (\(context))")
    case .identifier:
      Text("Press \(Text(role)) with Accessibility Identifier “\(command.value)” (\(context))")
    case .description:
      Text("Press \(Text(role)) with Accessibility Description “\(command.value)” (\(context))")
    case .value:
      Text("Click \(Text(role)) with Accessibility Value “\(command.value)” (\(context))")
    }
  }
}
