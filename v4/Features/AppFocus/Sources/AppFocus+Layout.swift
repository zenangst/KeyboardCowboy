import WindowFeature

extension AppFocus {
  static func layout(
    _ action: WindowFeature.Window.Tiling.Action, windows: [Window], snapshot: Snapshot,
  ) -> WindowFeature.Window.Tiling.Action? {
    guard let first = windows.first else { return nil }

    let count = windows.count
    switch action {
    case .arrangeLeftRight, .arrangeRightLeft, .arrangeTopBottom, .arrangeBottomTop:
      return count <= 2 ? .fill : action
    case .arrangeRightQuarters where count == 2:
      return .arrangeRightQuarters
    case .arrangeDynamicQuarters:
      guard let display = snapshot.displays.first(where: { $0.intersects(first.frame) }) else { return .fill }

      // Existing windows may retain their inset after the user changes the system preference.
      let tile = [snapshot.tilingMargin, 0, 8]
        .lazy
        .compactMap {
          WindowFeature.Window.Tiling.classify(first.frame, in: display, margin: $0)
        }
        .first
      let preferLeft = tile.map { [.left, .topLeft, .bottomLeft, .fill].contains($0) } ?? false
      return WindowFeature.Window.Tiling.resolvedAction(
        action,
        eligibleWindowCount: count,
        dynamicSide: preferLeft ? .left : .right,
      )
    default:
      return WindowFeature.Window.Tiling.resolvedAction(action, eligibleWindowCount: count)
    }
  }
}
