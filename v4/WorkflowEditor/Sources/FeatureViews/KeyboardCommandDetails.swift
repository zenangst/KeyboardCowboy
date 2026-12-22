import Commands
import KeyCodeSystem
import SwiftUI

extension DetailSplit.CommandsSection {
  @ViewBuilder
  func commandDetails(_ command: Command.KeyboardSequence) -> some View {
    if !command.isValid {
      Text("Invalid keyboard sequence.")
    } else if let playback = command.layoutPlayback {
      let keys = playback.keys
        .map { key in
          (key.modifiers.map(\.rawValue) + [key.label]).joined(separator: " + ")
        }
        .joined(separator: ", ")
      Text("Play Keyboard Shortcuts Using Current Layout: \(keys)")
        .commandSummary()
      if playback.iterations > 1 {
        Text("Iterations: \(playback.iterations)")
      }
      if let delay = command.meta.delay, delay > 0 {
        Text("Delay After Command: \(delay.formatted()) ms")
      }
      Text("Read-only in Editor")
    } else {
      KeyboardCommandDetails(command: command)
    }
  }
}

@Injectable
private struct KeyboardCommandDetails: View {
  let command: Command.KeyboardSequence

  @State private var layout: KeyCodeSystem.Layout?

  var content: some View {
    let keys = command.keys
      .map { key in
        let name = EditorShortcutBadge.keyName(key.keyCode, layout: layout)
        let modifiers = key.modifiers.map(\.rawValue.capitalized)
        return (modifiers + [name]).joined(separator: " + ")
      }
      .joined(separator: ", ")

    VStack(alignment: .leading) {
      Text("Play Keyboard Shortcuts: \(keys)")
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
