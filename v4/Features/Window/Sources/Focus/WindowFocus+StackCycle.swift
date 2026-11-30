import CoreGraphics

public extension WindowFocus {
  /// Cycles a captured stack independently of center and quarter focus.
  struct StackCycle: Sendable {
    private var order: [CGWindowID] = []

    public init() {}

    /// Supply eligible windows in front-to-back order and the observed focused window.
    /// A new stack includes only windows behind the anchor that overlap at least half
    /// the area of the smaller window. Raising a member does not reorder the stack.
    public mutating func select(windows: [SpatialWindow], focusedWindowID: CGWindowID) -> CGWindowID? {
      let windows = windows.filter(\.isValid)
      guard let anchorIndex = windows.firstIndex(where: { $0.id == focusedWindowID }) else {
        reset()
        return nil
      }

      let present = Set(windows.map(\.id))
      order.removeAll { !present.contains($0) }
      if order.count < 2 || !order.contains(focusedWindowID) {
        let anchor = windows[anchorIndex]
        order = [anchor.id]
        var seen: Set<CGWindowID> = [anchor.id]
        for candidate in windows.suffix(from: anchorIndex + 1)
          where Self.overlaps(anchor.frame, candidate.frame) && seen.insert(candidate.id).inserted
        {
          order.append(candidate.id)
        }
      }

      guard order.count > 1, let index = order.firstIndex(of: focusedWindowID) else { return nil }
      return order[(index + 1) % order.count]
    }

    public mutating func reset() {
      order.removeAll()
    }

    private static func overlaps(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
      let overlap = lhs.intersection(rhs)
      guard !overlap.isEmpty else { return false }
      let smallerArea = min(lhs.width * lhs.height, rhs.width * rhs.height)
      return overlap.width * overlap.height >= smallerArea / 2
    }
  }
}
