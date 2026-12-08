import Commands
import SwiftUI

@Injectable
struct WindowFocusFields: View {
  @Binding private var kind: Command.WindowFocus.Kind
  private let initialFocus: CommandEditorFocus?

  init(kind: Binding<Command.WindowFocus.Kind>, initialFocus: CommandEditorFocus? = nil) {
    _kind = kind
    self.initialFocus = initialFocus
  }

  var content: some View {
    GroupBox("Window Focus") {
      Picker("Action", selection: $kind) {
        ForEach(Command.WindowFocus.Kind.allCases.filter(\.isSupportedManually), id: \.self) { action in
          Text(action.focusLabel).tag(action)
        }
      }
      .pickerStyle(.menu)
      .commandEditorFocus(initialFocus)
    }
  }
}
