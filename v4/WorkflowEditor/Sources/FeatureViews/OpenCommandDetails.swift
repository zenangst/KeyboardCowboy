import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.Open) -> some View {
    VStack(alignment: .leading) {
      if command.path.isEmpty {
        Text("No destination set")
      } else {
        Text(verbatim: command.path)
          .commandSummary(lines: 1, label: Text("Destination: \(command.path)"))
          .truncationMode(.middle)
      }
      if let application = command.application {
        let name = application.displayName.isEmpty ? application.bundleIdentifier : application.displayName
        Text("Open With: \(name)")
          .commandSummary(lines: 1)
      } else {
        Text("Open With: Default Application")
      }
      if command.reuseBrowserTab == true, command.application?.bundleIdentifier.lowercased() == "com.apple.safari" {
        Text("For web URLs, try to reuse a Safari tab with the same URL.")
      }
    }
  }
}
