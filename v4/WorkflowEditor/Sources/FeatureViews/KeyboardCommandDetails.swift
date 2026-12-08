import Commands
import KeyCodeSystem
import SwiftUI

extension DetailSplit.CommandsSection {
  @ViewBuilder
  func commandDetails(_ command: Command.KeyboardSequence) -> some View {
    if command.isValid {
      KeyboardCommandDetails(command: command)
    } else {
      Text("Invalid keyboard sequence.")
    }
  }
}

private struct KeyboardCommandDetails: View {
  let command: Command.KeyboardSequence

  @State private var layout: KeyCodeSystem.Layout?

  var body: some View {
    let keys = command.keys
      .map { key in
        let name = EditorShortcutBadge.keyName(key.keyCode, layout: layout)
        let modifiers = key.modifiers.map(\.rawValue.capitalized)
        return (modifiers + [name]).joined(separator: " + ")
      }
      .joined(separator: ", ")

    VStack(alignment: .leading) {
      Text("Send Keys: \(keys)")
        .commandSummary()
      if let delay = command.meta.delay, delay > 0, delay < Double(Int64.max) {
        Text("Delay After Command: \(delay.formatted()) ms")
      }
    }
    .onAppear { layout = try? KeyCodeSystem.Layout.current() }
    .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
      layout = try? KeyCodeSystem.Layout.current()
    }
  }
}
