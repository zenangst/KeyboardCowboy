import Commands
import SwiftUI

@Injectable
struct UIElementButtonFields: View {
  @Binding var property: Command.UIElement.Property
  @Binding var value: String
  let initialFocus: CommandEditorFocus

  var content: some View {
    Picker("Match Button By", selection: $property) {
      Text("Title").tag(Command.UIElement.Property.title)
      Text("Accessibility Identifier").tag(Command.UIElement.Property.identifier)
      Text("Accessibility Description").tag(Command.UIElement.Property.description)
    }
    .pickerStyle(.menu)
    .focused(initialFocus, equals: .editor)
    let matchLabel: LocalizedStringKey = switch property {
    case .title: "Exact Button Title"
    case .identifier: "Exact Accessibility Identifier"
    case .description: "Exact Accessibility Description"
    case .value: "Exact Accessibility Value"
    }
    TextField(matchLabel, text: $value, axis: .vertical)
      .lineLimit(1 ... 4)
    Text("This must be the workflow’s only command. It can’t run from the Editor, a trigger, or another workflow.")
      .font(.caption)
      .foregroundStyle(.secondary)
    Text(
      "Run the saved workflow manually with kc. The button must match uniquely in the frontmost app’s focused window.",
    )
    .font(.caption)
    .foregroundStyle(.secondary)
  }
}
