import CoreGraphics

public extension WindowFocus {
  /// Cycles a captured stack independently of center and quarter focus.
  struct StackCycle: Sendable {
    public enum Direction: Sendable { case next, previous }

    private var order: [CGWindowID] = []
    private var previouslyVisible: Set<CGWindowID> = []
    private var referenceID: CGWindowID?

    public init() {}

    /// Supply eligible windows in front-to-back order and the observed focused window.
    /// A new stack includes only windows behind the anchor that overlap at least half
    /// the area of the smaller window. Raising a member does not reorder the stack.
    /// Newly visible overlapping windows join before their nearest stack member
    /// behind them in the live z-order, or at the end if none is behind them.
    public mutating func select(
      _ direction: Direction = .next, windows: [SpatialWindow], focusedWindowID: CGWindowID,
    ) -> CGWindowID? {
      let windows = windows.filter(\.isValid)
      guard let anchorIndex = windows.firstIndex(where: { $0.id == focusedWindowID }) else {
        reset()
        return nil
      }

      let present = Set(windows.map(\.id))
      defer { previouslyVisible = present }
      order.removeAll { !present.contains($0) }
      if referenceID.map(present.contains) != true { referenceID = order.first }
      if let reference = windows.first(where: { $0.id == referenceID }),
         order.contains(focusedWindowID) || !previouslyVisible.contains(focusedWindowID) {
        insertNewWindows(from: windows, overlapping: reference.frame)
      }
      if !order.contains(focusedWindowID) {
        let anchor = windows[anchorIndex]
        order = [anchor.id]
        referenceID = anchor.id
        var seen: Set<CGWindowID> = [anchor.id]
        for candidate in windows.suffix(from: anchorIndex + 1)
          where Self.overlaps(anchor.frame, candidate.frame) && seen.insert(candidate.id).inserted {
          order.append(candidate.id)
        }
      }

      return target(direction, from: focusedWindowID, excluding: [])
    }

    func target(_ direction: Direction, from focusedWindowID: CGWindowID, excluding excluded: Set<CGWindowID>) -> CGWindowID? {
      guard order.count > 1, let index = order.firstIndex(of: focusedWindowID) else { return nil }

      for distance in 1 ..< order.count {
        let step = direction == .next ? distance : order.count - distance
        let target = order[(index + step) % order.count]
        if !excluded.contains(target) { return target }
      }
      return nil
    }

    public mutating func reset() {
      order.removeAll()
      previouslyVisible.removeAll()
      referenceID = nil
    }

    private mutating func insertNewWindows(from windows: [SpatialWindow], overlapping frame: CGRect) {
      let members = Set(order)
      var seen = previouslyVisible.union(members)
      for (index, window) in windows.enumerated()
        where seen.insert(window.id).inserted && Self.overlaps(frame, window.frame) {
        let behind = windows.dropFirst(index + 1).first { members.contains($0.id) }
        let insertion = behind.flatMap { order.firstIndex(of: $0.id) } ?? order.endIndex
        order.insert(window.id, at: insertion)
      }
    }

    private static func overlaps(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
      let overlap = lhs.intersection(rhs)
      guard !overlap.isEmpty else { return false }

      let smallerArea = min(lhs.width * lhs.height, rhs.width * rhs.height)
      return overlap.width * overlap.height >= smallerArea / 2
    }
  }
}
