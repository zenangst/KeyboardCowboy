import Commands
import Configuration
import SwiftUI

struct OpenAppOptions: View {
  @Binding var modifiers: Set<Command.Application.Modifier>
  let allowsBackground: Bool

  var body: some View {
    ForEach(ConfigurationFile.newOpenAppModifiers, id: \.self) { modifier in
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
      .disabled(modifier == .background && !allowsBackground)
    }
    .toggleStyle(.checkbox)
  }
}
