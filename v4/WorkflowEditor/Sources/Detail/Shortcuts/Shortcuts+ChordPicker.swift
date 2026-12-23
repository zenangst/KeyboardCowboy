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
    var allowsModifiers = true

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
      if allowsModifiers {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: \.modifierGap) { modifierKeys }
          VStack(alignment: .leading, spacing: \.modifierGap) { modifierKeys }
        }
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
