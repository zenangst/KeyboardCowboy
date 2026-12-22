import Bonzai
import SwiftUI

struct EditorButtonStyle: ButtonStyle {
  @Environment(\.brand) private var brand
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isEnabled) private var enabled
  @Environment(\.isFocused) private var focused
  @Environment(\.keyboardShortcut) private var shortcut
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false

  var positive = false

  func makeBody(configuration: Configuration) -> some View {
    let pressed = configuration.isPressed
    let active = enabled && hovered
    let shape = RoundedRectangle(cornerRadius: brand.cornerRadius.medium, style: .continuous)
    let color = background(for: configuration.role)
    let emphasized = positive || shortcut == .defaultAction
    let calm = configuration.role == .cancel && !active
    let highlight = scheme == .dark ? 0.14 : 0.48
    configuration.label
      .font(.system(.body, design: .rounded, weight: .medium))
      .foregroundStyle(.primary)
      .frame(minHeight: 15)
      .padding(.vertical, brand.spacing.medium)
      .padding(.horizontal, brand.spacing.large)
      .background {
        shape.fill(color.opacity(calm ? 0 : active ? 0.6 : emphasized ? 0.5 : 0.35))
          .overlay {
            shape.fill(LinearGradient(
              stops: [
                .init(color: .white.opacity(highlight), location: 0),
                .init(color: .white.opacity(highlight / 3), location: 0.08),
                .init(color: .black.opacity(pressed ? 0.22 : 0.08), location: 1),
              ], startPoint: .top, endPoint: .bottom,
            ))
            .opacity(calm ? 0 : 1)
          }
          .overlay { shape.strokeBorder(color.opacity(active ? 0.85 : 0.45)) }
          .shadow(color: .black.opacity(active && !pressed ? 0.2 : 0), radius: 1, y: 2)
      }
      .overlay {
        if focused { shape.strokeBorder(.tint, lineWidth: 1.5) }
      }
      .contentShape(shape)
      .opacity(enabled ? 1 : 0.45)
      .offset(y: pressed && !reduceMotion ? 0.5 : 0)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: pressed)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: active)
      .onHover { hovered = $0 }
  }

  private func background(for role: ButtonRole?) -> AnyShapeStyle {
    if role == .destructive { return AnyShapeStyle(.red) }
    if role == .cancel { return AnyShapeStyle(.gray) }
    return AnyShapeStyle(.tint)
  }
}
