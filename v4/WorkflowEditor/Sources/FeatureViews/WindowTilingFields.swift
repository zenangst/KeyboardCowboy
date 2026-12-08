import Commands
import SwiftUI

struct WindowTilingFields: View {
  @Binding var kind: Command.WindowTiling.Kind

  var body: some View {
    Picker("Action", selection: $kind) {
      ForEach(Command.WindowTiling.Kind.allCases, id: \.self) { action in
        Text(action.tilingLabel).tag(action)
      }
    }
    .pickerStyle(.menu)
  }
}
