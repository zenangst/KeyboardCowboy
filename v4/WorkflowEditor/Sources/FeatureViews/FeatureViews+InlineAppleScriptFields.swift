import SwiftUI

@Injectable
struct InlineAppleScriptFields: View {
  @Binding var source: String
  let initialFocus: CommandEditorFocus

  var content: some View {
    GroupBox("AppleScript Source") {
      TextEditor(text: $source)
        .font(.body.monospaced())
        .autocorrectionDisabled()
        .accessibilityLabel("AppleScript Source")
        .frame(minHeight: 120, idealHeight: 160, maxHeight: 240)
        .commandEditorFocus(initialFocus)
    }

    Text("Manual Only • Review Activation after saving changes. Run the saved workflow with kc.")
      .font(.caption)
      .foregroundStyle(.secondary)
  }
}
