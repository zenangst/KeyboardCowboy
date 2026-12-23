import Commands
import KeyCodeSystem
import SwiftUI

@Injectable
struct SentKeystrokeFields: View {
  typealias Sequence = Command.KeyboardSequence

  struct Stroke: Identifiable {
    let id = UUID()
    var keyCode: UInt16?
    var savedModifiers: [Sequence.Modifier]? = []
    var shortcutID: String?
    var modifiers: [Sequence.Modifier] {
      get { savedModifiers ?? [] }
      set { savedModifiers = newValue }
    }
  }

  @Binding var strokes: [Stroke]
  let single: Bool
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
          SentKeystrokeRow(
            stroke: $stroke, strokes: $strokes, index: index, keys: keys,
            initialFocus: initialFocus, keyName: keyName,
          )
        }
      }
      Button("Add Keystroke") { strokes.append(Stroke()) }
        .commandEditorFocus(initialFocus, when: strokes.isEmpty)
        .disabled(single || strokes.count == Sequence.supportedLengths.upperBound)
    }
    .onAppear { layout = try? KeyCodeSystem.Layout.current() }
    .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
      layout = try? KeyCodeSystem.Layout.current()
    }
  }

  static func validKeys(in strokes: [Stroke]) -> [Sequence.Key]? {
    let keys = strokes.compactMap { stroke in
      stroke.keyCode.map { Sequence.Key(keyCode: $0, modifiers: stroke.savedModifiers, shortcutID: stroke.shortcutID) }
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

  private func keyName(_ code: UInt16) -> String {
    EditorShortcutBadge.keyName(code, layout: layout)
  }
}
