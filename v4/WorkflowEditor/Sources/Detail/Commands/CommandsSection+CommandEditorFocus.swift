import SwiftUI

typealias CommandEditorFocus = FocusState<DetailSplit.CommandsSection.FocusTarget?>.Binding

extension View {
  @ViewBuilder
  func commandEditorFocus(_ focus: CommandEditorFocus?, when isFirstControl: Bool = true) -> some View {
    if let focus, isFirstControl {
      focused(focus, equals: .editor)
    } else {
      self
    }
  }
}
