import Commands
import SwiftUI

@Injectable
struct MouseClickFields: View {
  private static let anchors: [Command.Mouse.Anchor] = [
    .topLeading, .top, .topTrailing,
    .leading, .center, .trailing,
    .bottomLeading, .bottom, .bottomTrailing,
  ]

  @Binding var anchor: Command.Mouse.Anchor
  let initialFocus: CommandEditorFocus

  var content: some View {
    GroupBox("Focused Window") {
      Picker("Left Click Position", selection: $anchor) {
        ForEach(Self.anchors, id: \.self) { anchor in
          Text(anchor.mousePositionLabel).tag(anchor)
        }
      }
      .pickerStyle(.menu)
      .focused(initialFocus, equals: .editor)
      Text("Manual Only").font(.caption).foregroundStyle(.secondary)
    }
  }
}
