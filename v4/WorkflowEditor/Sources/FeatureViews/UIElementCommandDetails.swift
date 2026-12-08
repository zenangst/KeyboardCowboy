import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.UIElement) -> some View {
    switch command.property {
    case .title:
      Text("Press Button with Title “\(command.value)” (Standalone, Manual Only)")
    case .identifier:
      Text("Press Button with Accessibility Identifier “\(command.value)” (Standalone, Manual Only)")
    }
  }
}
