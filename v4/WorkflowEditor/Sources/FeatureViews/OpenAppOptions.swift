import Commands
import Configuration
import SwiftUI

@Injectable
struct OpenAppOptions: View {
  @Binding var modifiers: Set<Command.Application.Modifier>
  var action: Command.Application.Action = .open

  var content: some View {
    let options = action == .peek ? ConfigurationFile.keyboardPeekModifiers : ConfigurationFile.newOpenAppModifiers
    ForEach(options, id: \.self) { modifier in
      Toggle(modifier.displayValue, isOn: Binding(
        get: { modifiers.contains(modifier) },
        set: { isOn in
          if isOn {
            modifiers.insert(modifier)
          } else {
            modifiers.remove(modifier)
          }
        },
      ))
      .disabled(action == .open && !Command.Application.supportsOpenModifiers(modifiers.union([modifier])))
    }
    .toggleStyle(.checkbox)
    if action == .open, !modifiers.isDisjoint(with: [.background, .hidden, .switchSpace]) {
      Text("Switch Space can’t be combined with opening in the background or hiding on open.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }
}
