import Commands
import SwiftUI

extension DetailSplit.CommandDetails {
  func commandDetails(_ command: Command.Script) -> some View {
    VStack(alignment: .leading) {
      Text(command.kind.editorLabel)
      switch command.source {
      case let .inline(script):
        Text(verbatim: script)
          .monospaced()
          .lineLimit(nil)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      case let .path(path):
        Text("File: \(Text(verbatim: path).monospaced())")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension Command.Script.Kind {
  var editorLabel: LocalizedStringResource {
    switch self {
    case .appleScript(variant: .regular): "AppleScript"
    case .appleScript(variant: .jxa): "JavaScript for Automation (JXA)"
    case .shellScript: "Shell Script"
    }
  }
}
