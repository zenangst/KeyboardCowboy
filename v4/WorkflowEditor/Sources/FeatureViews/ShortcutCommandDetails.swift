import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.Shortcut) -> some View {
    VStack {
      LabeledContent("Shortcut", value: command.shortcutIdentifier)
      if let variableName = command.variableName, !variableName.isEmpty {
        LabeledContent("Output Variable", value: variableName)
      }
    }
  }
}
