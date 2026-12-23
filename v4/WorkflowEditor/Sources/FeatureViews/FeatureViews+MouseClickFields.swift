import Commands
import SwiftUI

@Injectable
struct MouseClickFields: View {
  private static let anchors: [Command.Mouse.Anchor] = [
    .topLeading, .top, .topTrailing,
    .leading, .center, .trailing,
    .bottomLeading, .bottom, .bottomTrailing,
  ]

  @Binding var kind: Command.Mouse.Kind
  let leftOnly: Bool
  let initialFocus: CommandEditorFocus

  var content: some View {
    GroupBox("Focused Window") {
      Picker("Click Type", selection: $kind) {
        Text("Left Click").tag(Command.Mouse.Kind.click(target))
        Text("Right Click").tag(Command.Mouse.Kind.rightClick(target))
        Text("Double Click").tag(Command.Mouse.Kind.doubleClick(target))
      }
      .pickerStyle(.menu)
      .disabled(leftOnly)
      Picker("Click Position", selection: $kind) {
        ForEach(Self.anchors, id: \.self) { anchor in
          Text(anchor.mousePositionLabel).tag(positioned(at: anchor))
        }
      }
      .pickerStyle(.menu)
      .focused(initialFocus, equals: .editor)
      Text("Manual Only").font(.caption).foregroundStyle(.secondary)
    }
  }

  private var target: Command.Mouse.Target {
    switch kind {
    case let .click(target), let .rightClick(target), let .doubleClick(target): target
    }
  }

  private func positioned(at anchor: Command.Mouse.Anchor) -> Command.Mouse.Kind {
    switch kind {
    case .click: .click(.focused(anchor))
    case .rightClick: .rightClick(.focused(anchor))
    case .doubleClick: .doubleClick(.focused(anchor))
    }
  }
}
