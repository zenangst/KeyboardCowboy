import Bonzai
import SwiftUI

@Injectable
struct InlineScriptFields: View {
  @Environment(\.brand) private var brand
  @Binding var source: String
  let initialFocus: CommandEditorFocus
  let title: LocalizedStringKey

  var content: some View {
    GroupBox(title) {
      TextEditor(text: $source)
        .font(.body.monospaced())
        .autocorrectionDisabled()
        .accessibilityLabel(title)
        .frame(
          minHeight: brand.scriptEditorHeight.lowerBound, idealHeight: brand.preferredScriptEditorHeight,
          maxHeight: brand.scriptEditorHeight.upperBound,
        )
        .commandEditorFocus(initialFocus)
    }
  }
}
