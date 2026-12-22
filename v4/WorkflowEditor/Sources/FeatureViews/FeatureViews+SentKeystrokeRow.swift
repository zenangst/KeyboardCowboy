import Commands
import SwiftUI

extension SentKeystrokeFields {
  @Injectable
  struct SentKeystrokeRow: View {
    @Binding var stroke: Stroke
    @Binding var strokes: [Stroke]
    let index: Int
    let keys: [UInt16]
    let initialFocus: CommandEditorFocus
    let keyName: (UInt16) -> String

    var content: some View {
      let position = index + 1
      VStack(alignment: .leading) {
        Picker("Keystroke \(position)", selection: $stroke.keyCode) {
          Text("Choose a key").tag(nil as UInt16?)
          if let selected = stroke.keyCode, !keys.contains(selected) {
            Text(keyName(selected)).tag(Optional(selected))
          }
          ForEach(keys, id: \.self) { code in
            Text(keyName(code)).tag(Optional(code))
          }
        }
        .commandEditorFocus(initialFocus, when: index == strokes.startIndex)
        HStack {
          Button { strokes.swapAt(index, index - 1) } label: { Image(systemName: "arrow.up") }
            .accessibilityLabel("Move Keystroke \(position) Up")
            .disabled(index == strokes.startIndex)
          Button { strokes.swapAt(index, index + 1) } label: { Image(systemName: "arrow.down") }
            .accessibilityLabel("Move Keystroke \(position) Down")
            .disabled(index == strokes.count - 1)
          Button { strokes.remove(at: index) } label: { Image(systemName: "trash") }
            .accessibilityLabel("Remove Keystroke \(position)")
            .disabled(strokes.count == Sequence.supportedLengths.lowerBound)
        }
        ViewThatFits(in: .horizontal) {
          HStack { modifiers }
          VStack(alignment: .leading) { modifiers }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Modifiers for Keystroke \(position)")
      }
    }

    private var modifiers: some View {
      ForEach(Sequence.Modifier.allCases, id: \.self) { modifier in
        Toggle(modifier.rawValue.capitalized, isOn: Binding(
          get: { stroke.modifiers.contains(modifier) },
          set: { enabled in
            if enabled {
              stroke.modifiers.append(modifier)
            } else {
              stroke.modifiers.removeAll { $0 == modifier }
            }
          },
        ))
        .toggleStyle(.checkbox)
      }
    }
  }
}
