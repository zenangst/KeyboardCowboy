import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.Script) -> some View {
    let kind: LocalizedStringKey = switch command.kind {
    case .appleScript(variant: .regular): "AppleScript"
    case .appleScript(variant: .jxa): "JavaScript for Automation (JXA)"
    case .shellScript: "Shell Script"
    }
    let source = switch command.source {
    case .inline where command.kind == .shellScript: Text("Inline source")
    case let .inline(script): Text("Inline: \(Text(script).monospaced())")
    case let .path(path): Text("File: \(Text(path).monospaced())")
    }

    return VStack {
      Text(kind)
      source
        .lineLimit(2)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
