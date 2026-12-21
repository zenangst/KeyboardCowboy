import Carbon
import Commands
import Configuration
import KeyCodeSystem
import SwiftUI
import UniformTypeIdentifiers

extension DetailSplit {
  struct ChordPicker: View {
    let title: String
    let keys: [UInt16]
    let layout: KeyCodeSystem.Layout?
    @Binding var keyCode: UInt16?
    @Binding var modifiers: Set<EditorShortcutBadge.Modifier>

    var body: some View {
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
        HStack { modifierToggles }
        VStack(alignment: .leading) { modifierToggles }
      }
    }

    private var modifierToggles: some View {
      ForEach(EditorShortcutBadge.modifiers, id: \.self) { modifier in
        Toggle(modifier.rawValue.capitalized, isOn: Binding(
          get: { modifiers.contains(modifier) },
          set: { enabled in
            if enabled {
              modifiers.insert(modifier)
            } else {
              modifiers.remove(modifier)
            }
          },
        ))
        .toggleStyle(.checkbox)
      }
    }
  }
}

extension DetailSplit.ShortcutRow {
  func sequenceSummary(_ sequence: DetailSplit.SequenceEditor.Sequence, layout: KeyCodeSystem.Layout?) -> some View {
    let chords = sequence.chords.map { chord in
      let modifiers = EditorShortcutBadge.modifiers.filter { modifier in
        chord.modifiers.contains { $0.rawValue == modifier.rawValue }
      }
      let key = EditorShortcutBadge.keyName(chord.keyCode, layout: layout)
      return (modifiers.map(\.rawValue.capitalized) + [key]).joined(separator: " + ")
    }
    return VStack(alignment: .leading) {
      Text(chords.joined(separator: ", then "))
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
