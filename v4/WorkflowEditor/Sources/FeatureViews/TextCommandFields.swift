import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.Text) -> some View {
    switch command.kind {
    case let .insertText(insertion):
      Text(insertion.input)
        .lineLimit(2)
    }
  }
}

@Injectable
struct TextCommandFields: View {
  @Binding private var text: String
  private let initialFocus: CommandEditorFocus?

  init(text: Binding<String>, initialFocus: CommandEditorFocus? = nil) {
    _text = text
    self.initialFocus = initialFocus
  }

  var content: some View {
    GroupBox("Text") {
      TextField("Text to Insert", text: $text, axis: .vertical)
        .lineLimit(3 ... 6)
        .textFieldStyle(.roundedBorder)
        .commandEditorFocus(initialFocus)
    }
  }
}
