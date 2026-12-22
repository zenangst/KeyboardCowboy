import Commands
import KeyCodeSystem
import SwiftUI

@Injectable
struct SentKeystrokeFields: View {
  typealias Sequence = Command.KeyboardSequence

  struct Stroke: Identifiable {
    let id = UUID()
    var keyCode: UInt16?
    var modifiers: [Sequence.Modifier] = []
  }

  @Binding var strokes: [Stroke]
  let initialFocus: CommandEditorFocus
  @State private var layout: KeyCodeSystem.Layout?

  var content: some View {
    let keys = availableKeys
    VStack(alignment: .leading) {
      Text("These keys are sent when the command runs. Set the workflow’s activation shortcut separately.")
        .font(.caption)
        .foregroundStyle(.secondary)
      ForEach($strokes) { $stroke in
        if let index = strokes.firstIndex(where: { $0.id == stroke.id }) {
          fields(for: $stroke, at: index, keys: keys)
        }
      }
      Button("Add Keystroke") { strokes.append(Stroke()) }
        .commandEditorFocus(initialFocus, when: strokes.isEmpty)
        .disabled(strokes.count == Sequence.supportedLengths.upperBound)
    }
    .onAppear { layout = try? KeyCodeSystem.Layout.current() }
    .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
      layout = try? KeyCodeSystem.Layout.current()
    }
  }

  static func validKeys(in strokes: [Stroke]) -> [Sequence.Key]? {
    let keys = strokes.compactMap { stroke in
      stroke.keyCode.map { Sequence.Key(keyCode: $0, modifiers: stroke.modifiers) }
    }
    return keys.count == strokes.count && Sequence(keys: keys).isValid ? keys : nil
  }

  private var availableKeys: [UInt16] {
    (0 ..< 128)
      .map(UInt16.init)
      .filter { Sequence.Key(keyCode: $0).isValid && (layout == nil || EditorShortcutBadge.keyLegend(
        $0,
        layout: layout,
      ) != nil) }
      .sorted { keyName($0).localizedStandardCompare(keyName($1)) == .orderedAscending }
  }

  private func fields(for stroke: Binding<Stroke>, at index: Int, keys: [UInt16]) -> some View {
    let position = index + 1
    return VStack(alignment: .leading) {
      Picker("Keystroke \(position)", selection: stroke.keyCode) {
        Text("Choose a key").tag(nil as UInt16?)
        if let selected = stroke.wrappedValue.keyCode, !keys.contains(selected) {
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
        HStack { modifiers(stroke.modifiers) }
        VStack(alignment: .leading) { modifiers(stroke.modifiers) }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Modifiers for Keystroke \(position)")
    }
  }

  private func keyName(_ code: UInt16) -> String {
    EditorShortcutBadge.keyName(code, layout: layout)
  }

  private func modifiers(_ selection: Binding<[Sequence.Modifier]>) -> some View {
    ForEach(Sequence.Modifier.allCases, id: \.self) { modifier in
      Toggle(modifier.rawValue.capitalized, isOn: Binding(
        get: { selection.wrappedValue.contains(modifier) },
        set: { enabled in
          if enabled {
            selection.wrappedValue.append(modifier)
          } else {
            selection.wrappedValue.removeAll { $0 == modifier }
          }
        },
      ))
      .toggleStyle(.checkbox)
    }
  }
}
