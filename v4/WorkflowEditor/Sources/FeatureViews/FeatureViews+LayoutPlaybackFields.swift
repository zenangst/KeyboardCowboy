import Commands
import SwiftUI

@Injectable
struct LayoutPlaybackFields: View {
  typealias Playback = Command.KeyboardSequence.LayoutPlayback

  struct KeyDraft: Identifiable {
    let id = UUID()
    var label = ""
    var modifiers: [Playback.Key.Modifier] = []

    init() {}

    init(label: String, modifiers: [Playback.Key.Modifier] = []) {
      self.label = label
      self.modifiers = modifiers
    }

    init(_ key: Playback.Key) {
      label = key.label
      modifiers = key.modifiers
    }

    var key: Playback.Key { .init(label: label, modifiers: modifiers) }
  }

  @Binding var keys: [KeyDraft]
  @Binding var iterations: Int
  let single: Bool
  let initialFocus: CommandEditorFocus

  var content: some View {
    VStack(alignment: .leading) {
      Text("Keys are resolved using the current keyboard layout.")
        .font(.caption)
        .foregroundStyle(.secondary)
      ForEach($keys) { $key in
        if let index = keys.firstIndex(where: { $0.id == key.id }) {
          keyFields($key, index: index)
        }
      }
      if !single {
        Button("Add Keystroke") {
          keys.append(.init())
        }
        .commandEditorFocus(initialFocus, when: keys.isEmpty)
        .disabled(keys.count >= Command.KeyboardSequence.supportedLengths.upperBound / iterations)
        Stepper("Iterations: \(iterations)", value: $iterations, in: 1 ... maximumIterations)
        Text("Keystrokes × iterations must total 32 events or fewer.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder private func keyFields(_ key: Binding<KeyDraft>, index: Int) -> some View {
    let position = index + 1
    VStack(alignment: .leading) {
      TextField("Keystroke \(position) Label", text: key.label)
        .commandEditorFocus(initialFocus, when: index == keys.startIndex)
      HStack {
        Button { keys.swapAt(index, index - 1) } label: { Image(systemName: "arrow.up") }
          .accessibilityLabel("Move Keystroke \(position) Up")
          .disabled(index == keys.startIndex)
        Button { keys.swapAt(index, index + 1) } label: { Image(systemName: "arrow.down") }
          .accessibilityLabel("Move Keystroke \(position) Down")
          .disabled(index == keys.count - 1)
        Button { keys.remove(at: index) } label: { Image(systemName: "trash") }
          .accessibilityLabel("Remove Keystroke \(position)")
          .disabled(keys.count == Command.KeyboardSequence.supportedLengths.lowerBound)
      }
      Menu {
        ForEach(Self.modifiers.indices, id: \.self) { index in
          let option = Self.modifiers[index]
          Button {
            if let position = key.wrappedValue.modifiers.firstIndex(of: option.modifier) {
              key.wrappedValue.modifiers.remove(at: position)
            } else {
              key.wrappedValue.modifiers.append(option.modifier)
            }
          } label: {
            if key.wrappedValue.modifiers.contains(option.modifier) {
              Label(option.name, systemImage: "checkmark")
            } else {
              Text(option.name)
            }
          }
        }
      } label: {
        let names = key.wrappedValue.modifiers.compactMap { modifier in
          Self.modifiers.first(where: { $0.modifier == modifier })?.name
        }
        Label(names.isEmpty ? "Modifiers" : names.joined(separator: ", "), systemImage: "keyboard")
      }
      .accessibilityLabel("Modifiers for Keystroke \(position)")
    }
  }

  static func validPlayback(keys: [KeyDraft], iterations: Int) -> Playback? {
    let playback = Playback(keys: keys.map(\.key), iterations: iterations)
    return playback.isValid ? playback : nil
  }

  private var maximumIterations: Int {
    Command.KeyboardSequence.supportedLengths.upperBound / max(keys.count, 1)
  }

  private static let modifiers: [(modifier: Playback.Key.Modifier, name: String)] = [
    (.command, "Left Command"), (.rightCommand, "Right Command"),
    (.control, "Left Control"), (.rightControl, "Right Control"),
    (.option, "Left Option"), (.rightOption, "Right Option"),
    (.shift, "Left Shift"), (.rightShift, "Right Shift"),
    (.function, "Function"), (.capsLock, "Caps Lock"),
  ]
}
