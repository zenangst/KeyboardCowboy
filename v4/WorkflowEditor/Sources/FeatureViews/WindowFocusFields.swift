import Commands
import SwiftUI

@Injectable
struct WindowFocusFields: View {
  @Binding private var kind: Command.WindowFocus.Kind

  init(kind: Binding<Command.WindowFocus.Kind>) {
    _kind = kind
  }

  var content: some View {
    GroupBox("Window Focus") {
      Picker("Action", selection: $kind) {
        Text("Next Window in Space").tag(Command.WindowFocus.Kind.moveFocusToNextWindowGlobal)
        Text("Previous Window in Space").tag(Command.WindowFocus.Kind.moveFocusToPreviousWindowGlobal)
        if kind.cycleAction != .nextInSpace, kind.cycleAction != .previousInSpace {
          Text("Existing Action").tag(kind).disabled(true)
        }
      }
      .pickerStyle(.menu)
    }
  }
}
