import KeyCodeSystem
import SwiftUI

extension ModifierKeyboardDiagram {
  @Injectable
  struct ModifierKeycap: View {
    @Spacing private var spacing
    let key: KeyCodeSystem.KeyboardGeometry.Key
    let unit: CGFloat
    let layout: KeyCodeSystem.Layout?
    let active: Bool
    let choosing: Bool
    let highlighted: Bool
    let mapping: String?
    let onKey: (UInt16) -> Void

    var content: some View {
      let shape = KeycapShape(lowerInset: key.lowerInset * unit)
      let legend = ModifierKeyboardDiagram.legend(for: key.id, layout: layout)
      let border = highlighted || (choosing && active) ? Color.accentColor : .secondary.opacity(0.3)
      let size = CGSize(width: key.width * unit - spacing.small, height: key.height * unit - spacing.small)
      let origin = CGPoint(x: key.x * unit + spacing.compact, y: key.y * unit + spacing.compact)
      let fontSize = unit * (mapping == nil ? 0.33 : 0.25)
      Button {
        onKey(key.id)
      } label: {
        VStack(spacing: spacing.compact / 2) {
          Text(mapping ?? legend)
            .font(.system(size: fontSize, weight: .medium))
          if mapping != nil {
            Text(legend).font(.caption2).foregroundStyle(.secondary)
          }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.55)
        .padding(.horizontal, \.labelGap)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(highlighted ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.07), in: shape)
        .overlay { shape.strokeBorder(border) }
        .contentShape(shape)
      }
      .buttonStyle(.plain)
      .disabled(!active)
      .opacity(active ? 1 : 0.42)
      .accessibilityLabel(ModifierKeyboardDiagram.accessibleName(for: key.id, layout: layout))
      .accessibilityValue(mapping.map { "Mapping: \($0)" } ?? "")
      .frame(width: size.width, height: size.height)
      .offset(x: origin.x, y: origin.y)
    }
  }
}
