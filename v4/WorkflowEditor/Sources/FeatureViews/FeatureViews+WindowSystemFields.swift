import Commands
import SwiftUI

@Injectable
struct WindowSystemFields: View {
  @Binding var kind: Command.WindowSystem.Kind
  let initialFocus: CommandEditorFocus

  var content: some View {
    Picker("Action", selection: $kind) {
      ForEach(Command.WindowSystem.Kind.allCases, id: \.self) { action in
        Text(action.actionLabel).tag(action)
      }
    }
    .pickerStyle(.menu)
    .commandEditorFocus(initialFocus)
    Text(kind.scopeDescription)
      .font(.caption)
      .foregroundStyle(.secondary)
  }
}

extension Command.WindowSystem.Kind {
  var actionLabel: LocalizedStringResource {
    switch self {
    case .fillAllOpenWindows: "Fill All Open Windows"
    case .minimizeAllOpenWindows: "Minimize All Open Windows"
    }
  }

  var scopeDescription: LocalizedStringResource {
    switch self {
    case .fillAllOpenWindows:
      """
      Fills the usable area of the active display with each eligible visible window on that display, across apps. This \
      can bring other apps to the front.
      """
    case .minimizeAllOpenWindows:
      """
      Uses “Minimize All” in eligible apps with visible windows on any display. Apps without that menu action are \
      skipped.
      """
    }
  }
}
