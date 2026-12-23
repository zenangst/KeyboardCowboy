import Commands
import Configuration
import SwiftUI

extension DetailSplit.CommandsSection.Editing {
  func newSystem(_ command: ConfigurationFile.SystemCommand) {
    editSystem(command, commandID: nil)
  }

  func editSystem(_ command: ConfigurationFile.SystemCommand, commandID: String?) {
    guard let revision = configuration.renameDraft() else { return }

    values.input = ""
    values.application = nil
    values.spaceOption = false
    switch command {
    case let .navigation(.desktop(number)), let .navigation(.moveWindowToDesktop(number)):
      values.input = String(number)
    case let .navigation(.openAppInSpace(bundleID)) where !bundleID.isEmpty:
      values.application = .init(bundleIdentifier: bundleID, bundleName: "", path: "")
    case let .navigation(.nextSpace(option)), let .navigation(.previousSpace(option)),
         let .navigation(.lastFocusedWindow(option)):
      values.spaceOption = option
    default: break
    }
    error = nil
    draft = .init(revision: revision, commandID: commandID, kind: .system(command))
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
