import Commands
import SwiftUI

struct WindowSystemFields: View {
  @Binding var kind: Command.WindowSystem.Kind
  let initialFocus: CommandEditorFocus

  var body: some View {
    Picker("Action", selection: $kind) {
      Text(Command.WindowSystem.Kind.fillAllOpenWindows.actionLabel).tag(Command.WindowSystem.Kind.fillAllOpenWindows)
      Text(Command.WindowSystem.Kind.minimizeAllOpenWindows.actionLabel).tag(Command.WindowSystem.Kind.minimizeAllOpenWindows)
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
      "Fills the usable area of the active display with each eligible visible window on that display, across apps. This can bring other apps to the front."
    case .minimizeAllOpenWindows:
      "Uses “Minimize All” in eligible apps with visible windows on any display. Apps without that menu action are skipped."
    }
  }
}
