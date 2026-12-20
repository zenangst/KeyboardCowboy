import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.Text) -> some View {
    switch command.kind {
    case let .insertText(insertion):
      VStack(alignment: .leading) {
        Text(insertion.input)
          .lineLimit(2)
        Text("Insert Text · \(insertion.mode.rawValue)")
        if insertion.actions.contains(.insertEnter) {
          Text("Return may submit input · review required")
          Text("Unavailable for keyboard execution.")
            .foregroundStyle(.secondary)
        }
      }
    }
  }
}

@Injectable
struct TextCommandFields: View {
  @Binding private var text: String
  @Binding private var mode: Command.Text.Insertion.Mode
  @Binding private var insertsReturn: Bool
  private let initialFocus: CommandEditorFocus?

  init(
    text: Binding<String>, mode: Binding<Command.Text.Insertion.Mode>, insertsReturn: Binding<Bool>,
    initialFocus: CommandEditorFocus? = nil,
  ) {
    _text = text
    _mode = mode
    _insertsReturn = insertsReturn
    self.initialFocus = initialFocus
  }

  var content: some View {
    GroupBox("Insert Text") {
      VStack(alignment: .leading) {
        TextField("Text to Insert", text: $text, axis: .vertical)
          .lineLimit(3 ... 6)
          .textFieldStyle(.roundedBorder)
          .commandEditorFocus(initialFocus)
        Picker("Mode", selection: $mode) {
          ForEach(Command.Text.Insertion.Mode.allCases, id: \.self) { mode in
            Text(mode.rawValue).tag(mode)
          }
        }
        .pickerStyle(.menu)
        Toggle("Press Return after inserting text", isOn: $insertsReturn)
        if insertsReturn {
          Text("Return may submit input. This command cannot run from a keyboard trigger.")
            .font(.caption)
        }
      }
    }
  }
}
