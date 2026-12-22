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
  var toolbar = false

  func makeBody(configuration: Configuration) -> some View {
    let pressed = configuration.isPressed
    let active = enabled && hovered
    let shape = RoundedRectangle(cornerRadius: brand.cornerRadius.medium, style: .continuous)
    let emphasis = actionColor(for: configuration.role)
    let base = toolbar || configuration.role == .cancel ? AnyShapeStyle(.gray) : AnyShapeStyle(.tint)
    let color = emphasis.map { AnyShapeStyle($0) } ?? base
    let opacity = emphasis == nil ? (active ? 0.6 : 0.35) : (active ? 0.8 : 0.65)
    let calm = configuration.role == .cancel && !active
    let highlight = scheme == .dark ? 0.14 : 0.48
    configuration.label
      .font(.system(.body, design: .rounded, weight: emphasis == nil ? .medium : .semibold))
      .foregroundStyle(toolbar && !active && !focused ? .secondary : .primary)
      .frame(minHeight: 15)
      .padding(.vertical, brand.spacing.medium)
      .padding(.horizontal, brand.spacing.large)
      .background {
        shape.fill(color.opacity(calm ? 0 : opacity))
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
          .overlay { shape.strokeBorder(color.opacity(active || emphasis != nil ? 0.85 : 0.45)) }
          .shadow(color: .black.opacity(active && !pressed ? 0.2 : 0), radius: 1, y: 2)
          .opacity(toolbar && !active ? 0 : 1)
      }
      .overlay {
        if focused { shape.strokeBorder(color, lineWidth: 1.5) }
      }
      .contentShape(shape)
      .opacity(enabled ? 1 : 0.45)
      .offset(y: pressed && !reduceMotion ? 0.5 : 0)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: pressed)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: active)
      .onHover { hovered = $0 }
  }

  private func actionColor(for role: ButtonRole?) -> Color? {
    if role == .destructive { return .red }
    if role == .cancel { return nil }
    return positive || shortcut == .defaultAction ? .green : nil
  }
}
