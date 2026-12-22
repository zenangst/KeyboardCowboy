import Commands
import SwiftUI

@Injectable
struct WindowTilingFields: View {
  @Binding var kind: Command.WindowTiling.Kind
  var actions = Command.WindowTiling.Kind.allCases
  var initialFocus: CommandEditorFocus?

  var content: some View {
    Picker("Action", selection: $kind) {
      ForEach(actions, id: \.self) { action in
        Text(action.tilingLabel).tag(action)
      }
    }
    .pickerStyle(.menu)
    .commandEditorFocus(initialFocus)
  }
}
