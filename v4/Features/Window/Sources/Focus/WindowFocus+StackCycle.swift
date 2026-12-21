import CoreGraphics

public extension WindowFocus {
  /// Cycles a captured stack independently of center and quarter focus.
  struct StackCycle: Sendable {
    public enum Direction: Sendable { case next, previous }

    private var order: [CGWindowID] = []
    private var previousFrames: [CGWindowID: CGRect] = [:]
    private var referenceID: CGWindowID?

    public init() {}

    /// Supply eligible windows in front-to-back order and the observed focused window.
    /// A new stack includes only windows behind the anchor that overlap at least half
    /// the area of the smaller window. Raising a member does not reorder the stack.
    /// Reconcile membership against the reference window's live frame. New
    /// overlaps join before their nearest member behind them in live z-order.
    public mutating func select(
      _ direction: Direction = .next, windows: [SpatialWindow], focusedWindowID: CGWindowID,
    ) -> CGWindowID? {
      let windows = windows.filter(\.isValid)
      guard let anchorIndex = windows.firstIndex(where: { $0.id == focusedWindowID }) else {
        reset()
        return nil
      }

      let frames = Dictionary(windows.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
      let previousReference = referenceID.flatMap { previousFrames[$0] }
      defer { previousFrames = frames }
      order.removeAll { frames[$0] == nil }
      if referenceID.flatMap({ frames[$0] }) == nil { referenceID = order.first }
      if let referenceID, let reference = frames[referenceID] {
        order.removeAll { id in frames[id].map { !Self.overlaps(reference, $0) } ?? true }
        let oldFrames = previousFrames
        func enteredStack(_ window: SpatialWindow) -> Bool {
          guard Self.overlaps(reference, window.frame) else { return false }
          guard let previousReference, let oldFrame = oldFrames[window.id] else { return true }

          return !Self.overlaps(previousReference, oldFrame)
        }
        if order.contains(focusedWindowID) || enteredStack(windows[anchorIndex]) {
          insertNewWindows(from: windows, where: enteredStack)
        }
      }
      if !order.contains(focusedWindowID) {
        let anchor = windows[anchorIndex]
        order = [anchor.id]
        referenceID = anchor.id
        var seen: Set<CGWindowID> = [anchor.id]
        for candidate in windows.suffix(from: anchorIndex + 1) {
          guard Self.overlaps(anchor.frame, candidate.frame), seen.insert(candidate.id).inserted else { continue }

          order.append(candidate.id)
        }
      }

      return target(direction, from: focusedWindowID, excluding: [])
    }

    func target(
      _ direction: Direction,
      from focusedWindowID: CGWindowID,
      excluding excluded: Set<CGWindowID>,
    ) -> CGWindowID? {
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
      previousFrames.removeAll()
      referenceID = nil
    }

    private mutating func insertNewWindows(from windows: [SpatialWindow], where enteredStack: (SpatialWindow) -> Bool) {
      let members = Set(order)
      var seen = members
      for (index, window) in windows.enumerated() where seen.insert(window.id).inserted && enteredStack(window) {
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
