import Commands
import InputSourceSystem
import SwiftUI

extension DetailSplit.CommandDetails {
  func commandDetails(_ command: Command.InputSource, inputSources: [InputSource]) -> some View {
    if !command.isValid {
      Text("Invalid input source ID.")
    } else if let source = inputSources.first(where: { $0.id == command.inputSourceID }) {
      Text("\(source.localizedName) (\(source.id))")
    } else {
      Text("Unavailable input source: \(command.inputSourceID)")
    }
  }

  func dismissNotificationDetails() -> some View {
    Text("Dismisses one notification or expands a collapsed notification stack.")
  }
}

extension DetailSplit.CommandFields {
  func inputSourceFields(
    selection: Binding<String>, inputSources: [InputSource], initialFocus: CommandEditorFocus,
  ) -> some View {
    let id = selection.wrappedValue
    let selected = inputSources.first { $0.id == id }
    return LabeledContent("Input Source") {
      Menu {
        ForEach(inputSources, id: \.id) { source in
          Button {
            selection.wrappedValue = source.id
          } label: {
            Text(verbatim: source.localizedName)
          }
        }
      } label: {
        if let selected {
          Text(verbatim: selected.localizedName)
        } else {
          Text(id.isEmpty ? "Choose Input Source" : "Unavailable: \(id)")
        }
      }
      .focused(initialFocus, equals: .editor)
      .disabled(inputSources.isEmpty)
    }
  }
}
