import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.InputSource) -> some View {
    if command.isValid {
      Text("Input source ID: \(command.inputSourceID)")
    } else {
      Text("Invalid input source ID.")
    }
  }

  func dismissNotificationDetails() -> some View {
    Text("Dismisses one notification or expands a collapsed notification stack.")
  }
}
