import Carbon
import Commands
import Configuration
import KeyCodeSystem
import SwiftUI
import UniformTypeIdentifiers

extension DetailSplit {
  @Injectable
  struct ChordPicker: View {
    let title: String
    let keys: [UInt16]
    let layout: KeyCodeSystem.Layout?
    @Binding var keyCode: UInt16?
    @Binding var modifiers: Set<EditorShortcutBadge.Modifier>

    var content: some View {
      Picker(title, selection: $keyCode) {
        Text("Choose a key").tag(nil as UInt16?)
        if let keyCode, !keys.contains(keyCode) {
          Text(EditorShortcutBadge.keyName(keyCode, layout: layout)).tag(Optional(keyCode))
        }
        ForEach(keys, id: \.self) { key in
          Text(EditorShortcutBadge.keyName(key, layout: layout)).tag(Optional(key))
        }
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 5) { modifierKeys }
        VStack(alignment: .leading, spacing: 5) { modifierKeys }
      }
    }

    private var modifierKeys: some View {
      ForEach(EditorShortcutBadge.modifiers, id: \.self) { modifier in
        let selected = modifiers.contains(modifier)
        Button {
          modifiers.formSymmetricDifference([modifier])
        } label: {
          EditorKeycap(
            legend: EditorShortcutBadge.symbol(modifier), modifierName: modifier.rawValue, selected: selected,
          )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(modifier.rawValue.capitalized)
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
  }
}

extension DetailSplit.ShortcutRow {
  func sequenceSummary(_ sequence: DetailSplit.SequenceEditor.Sequence, layout: KeyCodeSystem.Layout?) -> some View {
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
