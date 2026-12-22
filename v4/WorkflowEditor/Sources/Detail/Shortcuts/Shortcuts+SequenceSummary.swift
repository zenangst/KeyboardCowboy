import KeyCodeSystem
import SwiftUI

extension DetailSplit {
  @Injectable
  struct SequenceSummary: View {
    let sequence: SequenceEditor.Sequence
    let layout: KeyCodeSystem.Layout?

    var content: some View {
      VStack(alignment: .leading) {
        EditorChordChain(chords: sequence.chords) { chord in
          EditorShortcutBadge(activation: .init(keyCode: chord.keyCode, modifiers: chord.modifiers), layout: layout)
        }
        Text(sequence.bundleIdentifier.map { "Only when \($0) is frontmost." } ?? "Global")
        if sequence.heldLeader == true {
          Text("Hold the first key across matches. Tap it alone to send it normally.")
        } else if sequence.leaderKey == true {
          Text("Suppresses matched keystrokes and replays an unused prefix.")
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
