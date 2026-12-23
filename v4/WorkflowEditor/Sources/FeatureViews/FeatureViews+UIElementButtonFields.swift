import Commands
import SwiftUI

@Injectable
struct UIElementButtonFields: View {
  @Binding var role: Command.UIElement.Role
  @Binding var property: Command.UIElement.Property
  @Binding var value: String
  let standalone: Bool
  let handoff: Bool
  let manualChain: Bool
  let initialFocus: CommandEditorFocus

  var content: some View {
    Picker("Element Role", selection: $role) {
      Text("Button").tag(Command.UIElement.Role.button)
      Text("Radio Button").tag(Command.UIElement.Role.radioButton)
      Text("Menu Button").tag(Command.UIElement.Role.menuButton)
      Text("Pop Up Button").tag(Command.UIElement.Role.popUpButton)
      if standalone || role == .staticText { Text("Static Text").tag(Command.UIElement.Role.staticText) }
      Text("Any Role").tag(Command.UIElement.Role.wildcard)
    }
    .pickerStyle(.menu)
    .disabled(handoff || manualChain)
    .onChange(of: role) { _, newRole in
      if newRole == .staticText, property != .value {
        property = .value
      } else if newRole != .staticText, property == .value {
        property = .title
      }
    }
    Picker("Match Element By", selection: $property) {
      if role == .staticText {
        Text("Value").tag(Command.UIElement.Property.value)
      } else {
        Text("Title").tag(Command.UIElement.Property.title)
        Text("Accessibility Identifier").tag(Command.UIElement.Property.identifier)
        Text("Accessibility Description").tag(Command.UIElement.Property.description)
      }
    }
    .pickerStyle(.menu)
    .disabled(handoff || manualChain)
    .focused(initialFocus, equals: .editor)
    let matchLabel: LocalizedStringKey = switch property {
    case .title: "Exact Title"
    case .identifier: "Exact Accessibility Identifier"
    case .description: "Exact Accessibility Description"
    case .value: "Exact Accessibility Value"
    }
    TextField(matchLabel, text: $value, axis: .vertical)
      .lineLimit(1 ... 4)
    if manualChain {
      Text("Manual only. Match each UI element in the window focused when the workflow starts.")
    } else if handoff {
      Text("Requires a reviewed keyboard shortcut. The menu determines the destination window or sheet.")
    } else {
      Text("Button presses share the original window. To add static text after a click, start with a left click.")
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(
        "Run manually with kc. The element must match uniquely in the frontmost app’s focused window.",
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
}
