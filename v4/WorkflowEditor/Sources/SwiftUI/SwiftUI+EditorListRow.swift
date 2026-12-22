import SwiftUI

extension View {
  func editorListRow(selected: Bool, focused: Bool, highlight: some ShapeStyle = .tint) -> some View {
    background {
      NativeSelectionOverride()
        .allowsHitTesting(false)
      if selected {
        Rectangle()
          .fill(highlight.opacity(focused ? 0.32 : 0.18))
          .cornerRadius(\.large)
          .allowsHitTesting(false)
      }
    }
  }
}

// Keep native selection, keyboard navigation and dragging, but draw only the group highlight.
private struct NativeSelectionOverride: NSViewRepresentable {
  final class Anchor: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      var ancestor = superview
      while let view = ancestor {
        if let table = view as? NSTableView {
          table.selectionHighlightStyle = .none
          return
        }
        ancestor = view.superview
      }
    }
  }

  func makeNSView(context: Context) -> Anchor { Anchor() }
  func updateNSView(_ nsView: Anchor, context: Context) {}
}
