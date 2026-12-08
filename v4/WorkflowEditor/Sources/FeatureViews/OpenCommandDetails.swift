import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.Open) -> some View {
    VStack {
      LabeledContent("Destination") {
        if command.path.isEmpty {
          Text("No destination set")
        } else {
          Text(command.path)
        }
      }
      LabeledContent("Open With") {
        if let application = command.application {
          Text(application.displayName.isEmpty ? application.bundleIdentifier : application.displayName)
        } else {
          Text("Default Application")
        }
      }
      if command.reuseBrowserTab == true, command.application?.bundleIdentifier.lowercased() == "com.apple.safari" {
        Text("For web URLs, try to reuse a Safari tab with the same URL.")
      }
    }
  }
}
