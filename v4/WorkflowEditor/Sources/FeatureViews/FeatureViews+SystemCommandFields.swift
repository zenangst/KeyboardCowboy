import Commands
import Configuration
import SwiftUI

extension DetailSplit.CommandsSection.Editing {
  func newSystem(_ command: ConfigurationFile.SystemCommand) {
    guard let revision = configuration.renameDraft() else { return }

    values.input = ""
    values.application = nil
    values.spaceOption = false
    error = nil
    draft = .init(revision: revision, commandID: nil, kind: .system(command))
  }
}

extension DetailSplit.CommandsSection.Values {
  func systemCommand(_ template: ConfigurationFile.SystemCommand) -> ConfigurationFile.SystemCommand? {
    switch template {
    case .navigation(.desktop), .navigation(.moveWindowToDesktop):
      guard let number = Int(input), number > 0 else { return nil }

      if case .navigation(.desktop) = template { return .navigation(.desktop(number)) }
      return .navigation(.moveWindowToDesktop(number))
    case .navigation(.openAppInSpace):
      guard let id = application?.bundleIdentifier, Command.Open.isBundleIdentifier(id) else { return nil }

      return .navigation(.openAppInSpace(bundleID: id))
    case .navigation(.nextSpace): return .navigation(.nextSpace(wrap: spaceOption))
    case .navigation(.previousSpace): return .navigation(.previousSpace(wrap: spaceOption))
    case .navigation(.lastFocusedWindow): return .navigation(.lastFocusedWindow(acrossSpaces: spaceOption))
    case .navigation(.backSpace), .dock, .showNotificationCenter: return template
    }
  }
}

@Injectable
struct SystemCommandFields: View {
  let command: ConfigurationFile.SystemCommand
  let form: Binding<DetailSplit.CommandsSection.Values>
  let focus: CommandEditorFocus

  var content: some View {
    switch command {
    case .navigation(.desktop), .navigation(.moveWindowToDesktop):
      TextField("Desktop Number", text: form.input)
        .focused(focus, equals: .editor)
      Text("Enter a desktop number starting at 1.").font(.caption)
    case .navigation(.openAppInSpace):
      AppTargetPicker(application: form.application, mode: .required, initialFocus: focus)
    case .navigation(.nextSpace), .navigation(.previousSpace):
      Toggle("Wrap Around", isOn: form.spaceOption).focused(focus, equals: .editor)
    case .navigation(.lastFocusedWindow):
      Toggle("Across Spaces", isOn: form.spaceOption).focused(focus, equals: .editor)
    case .navigation(.backSpace), .dock, .showNotificationCenter:
      Text(command.name).focusable().focused(focus, equals: .editor)
    }
  }
}
