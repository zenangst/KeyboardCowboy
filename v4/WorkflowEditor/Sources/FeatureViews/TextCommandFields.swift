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

  init(text: Binding<String>) {
    _text = text
  }

  var content: some View {
    GroupBox("Text") {
      TextField("Text to Insert", text: $text, axis: .vertical)
        .lineLimit(3 ... 6)
        .textFieldStyle(.roundedBorder)
    }
  }
}
