import SwiftUI

extension WindowManagementFields {
  @Injectable
  struct WindowNumberField: View {
    let label: LocalizedStringResource
    @Binding var text: String

    var content: some View {
      LabeledContent {
        TextField(text: $text) { Text(label) }.labelsHidden()
      } label: {
        Text(label)
      }
    }
  }
}
