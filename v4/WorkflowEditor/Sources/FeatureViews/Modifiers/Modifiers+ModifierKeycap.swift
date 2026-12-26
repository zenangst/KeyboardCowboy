import KeyCodeSystem
import SwiftUI

extension ModifierKeyboardDiagram {
  @Injectable
  struct ModifierKeycap: View {
    @Spacing private var spacing
    let code: UInt16
    let height: CGFloat
    let lowerInset: CGFloat
    let layout: KeyCodeSystem.Layout?
    let active: Bool
    let choosing: Bool
    let highlighted: Bool
    let mapping: ModifierKeyboardDiagram.Mapping?
    let onKey: (UInt16) -> Void

    var content: some View {
      let shape = KeycapShape(lowerInset: lowerInset)
      let border = highlighted || (choosing && active) || mapping?.isEnabled == true
        ? Color.accentColor : .secondary.opacity(0.3)
      Button {
        onKey(code)
      } label: {
        keyLabel
          .padding(.horizontal, spacing.compact)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(highlighted ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.07), in: shape)
          .overlay { shape.strokeBorder(border) }
          .contentShape(shape)
      }
      .buttonStyle(.plain)
      .disabled(!active)
      .opacity(active ? 1 : 0.42)
      .accessibilityLabel(ModifierKeyboardDiagram.accessibleName(for: code, layout: layout))
      .accessibilityValue(mapping?.accessibilityDescription(layout: layout) ?? "")
      .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    @ViewBuilder private var keyLabel: some View {
      let legend = ModifierKeyboardDiagram.outputLegend(for: code, layout: layout)
      if let mapping {
        let fontSize = min(height * 0.21, 13)
        let tap = ModifierKeyboardDiagram.outputLegend(for: mapping.tap, layout: layout)
        let hold = mapping.hold.map { ModifierKeyboardDiagram.outputLegend(for: $0, layout: layout) } ?? "–"
        VStack(spacing: 0) {
          HStack(spacing: spacing.compact) {
            Text(legend)
            Image(systemName: mapping.isEnabled ? "checkmark.circle.fill" : "minus.circle")
              .foregroundStyle(mapping.isEnabled ? Color.accentColor : Color.secondary)
          }
          .fontWeight(.semibold)
          Text("Tap \(tap)")
          Text("Hold \(hold)")
        }
        .font(.system(size: fontSize))
        .lineLimit(1)
        .minimumScaleFactor(0.6)
      } else {
        Text(ModifierKeyboardDiagram.legend(for: code, layout: layout).uppercased())
          .font(.system(size: min(height * 0.33, 18), weight: .medium))
          .lineLimit(1)
          .minimumScaleFactor(0.55)
      }
    }
  }
}
