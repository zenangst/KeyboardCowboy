import Commands
import SwiftUI

struct WindowManagementFields: View {
  @Binding var kind: Command.WindowManagement.Kind
  let initialFocus: CommandEditorFocus

  var body: some View {
    Picker("Action", selection: $kind) {
      Text("Center Window").tag(Command.WindowManagement.Kind.center)
      Text("Move to Next Display and Center").tag(Command.WindowManagement.Kind.moveToNextDisplay(mode: .center))
      Text("Move to Next Display and Keep Relative Position").tag(Command.WindowManagement.Kind.moveToNextDisplay(mode: .relative))
    }
    .pickerStyle(.menu)
    .focused(initialFocus, equals: .editor)
  }
}
