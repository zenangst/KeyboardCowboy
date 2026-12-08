import SwiftUI

public struct SurfaceStyle: Sendable {
  public struct Layout: Equatable, Sendable {
    public let padding: CGFloat
    public let cornerRadius: CGFloat

    public init(padding: CGFloat, cornerRadius: CGFloat) {
      self.padding = padding
      self.cornerRadius = cornerRadius
    }
  }

  private let layouts: [Layout]
  fileprivate let background: AnyShapeStyle

  /// Layouts are ordered outermost first. Deeper surfaces use the last layout.
  public init(outer: Layout, nested: [Layout] = [], background: some ShapeStyle) {
    layouts = [outer] + nested
    self.background = AnyShapeStyle(background)
  }

  func layout(atDepth depth: Int) -> Layout {
    layouts[min(depth, layouts.count - 1)]
  }
}

private extension EnvironmentValues {
  @Entry var bonzaiSurfaceDepth = 0
}

private struct SurfaceModifier: ViewModifier {
  @Environment(\.bonzaiSurfaceDepth) private var depth
  let style: SurfaceStyle

  func body(content: Content) -> some View {
    let layout = style.layout(atDepth: depth)
    content
      .padding(layout.padding)
      .background(style.background, in: RoundedRectangle(cornerRadius: layout.cornerRadius))
      .environment(\.bonzaiSurfaceDepth, depth + 1)
  }
}

public extension View {
  /// Styles this surface and advances the layout level only for surfaces inside it.
  func surface(_ style: SurfaceStyle) -> some View {
    modifier(SurfaceModifier(style: style))
  }
}
