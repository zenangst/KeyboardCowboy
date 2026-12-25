import CoreGraphics

public extension WindowFocus {
  enum DirectionalSearch {
    public enum Direction: CaseIterable, Sendable {
      case left, right, up, down
    }

    public struct Window: Sendable {
      public let id: CGWindowID
      public let frame: CGRect

      public init(id: CGWindowID, frame: CGRect) {
        self.id = id
        self.frame = frame
      }
    }

    public struct Match: Equatable, Sendable {
      public enum Branch: Equatable, Sendable {
        case twoWindowToggle, adjacentPane, directHit, constrainedHit, offAxis, displayCenter, displayEdge
      }

      public let windowID: CGWindowID
      public let direction: Direction
      public let branch: Branch
    }

    /// With one eligible window besides the anchor, try to resolve that window's exact
    /// AX identity before scanning. Return `nil` from `resolveAXIdentity` when unavailable.
    /// The primary scan uses top-left global coordinates. Supply eligible windows and
    /// visible display frames in their original order, and classify tiling on the initial
    /// probe display. The hit test must also return an exact AX window identity.
    /// On a scan miss, the resolver can also verify a display-center fallback target.
    /// With `forwardOnly`, candidates must overlap the anchor on the perpendicular axis;
    /// toggles and fallbacks cannot select behind it.
    /// This selector does not perform focus effects.
    public static func select(
      from anchor: Window,
      windows: [Window],
      direction: Direction,
      visibleFrames: [CGRect],
      tiling: Tiling? = nil,
      spacing: CGFloat = 0,
      mainDisplayFrame: CGRect? = nil,
      deadzoneSpacing: CGFloat? = nil,
      forwardOnly: Bool = false,
      maxProbes: Int = 1024,
      resolveAXIdentity: ((Window) throws -> CGWindowID?)? = nil,
      hitAt: (CGPoint) throws -> CGWindowID?,
    ) throws -> Match? {
      try Task.checkCancellation()
      guard anchor.id != 0, valid(anchor.frame) else { return nil }

      let candidates = windows.filter {
        $0.id != 0 && $0.id != anchor.id && valid($0.frame)
          && (!forwardOnly || direction.isForward($0.frame, from: anchor.frame))
      }
      guard let first = candidates.first else { return nil }

      if candidates.count == 1, let resolveAXIdentity {
        let resolvedID = try resolveAXIdentity(first)
        try Task.checkCancellation()
        if resolvedID == first.id {
          return .init(windowID: first.id, direction: direction, branch: .twoWindowToggle)
        }
      }

      guard spacing.isFinite, spacing >= 0, maxProbes > 0 else { return nil }

      let displays = visibleFrames.filter(valid)
      guard !displays.isEmpty else { return nil }

      if forwardOnly, candidates.count > 1, let resolveAXIdentity,
         let pane = adjacentPane(from: anchor.frame, candidates: candidates, direction: direction, displays: displays) {
        return try verifiedPane(pane, candidates: candidates, direction: direction, resolve: resolveAXIdentity)
      }

      // With exact resolution available, handoffs use window alignment instead
      // of accepting the first window touched by a single off-center probe.
      let sourceDisplay = resolveAXIdentity != nil && displays.count > 1
        ? display(containing: anchor.frame, among: displays) : nil

      let bounds = candidates.dropFirst().reduce(first.frame) { $0.union($1.frame) }
      guard valid(bounds), (bounds.maxX + spacing).isFinite, (bounds.maxY + spacing).isFinite else { return nil }

      let scan = Scan(frame: anchor.frame, candidates: candidates, bounds: bounds, displays: displays,
                      sourceDisplay: sourceDisplay, spacing: spacing,
                      deadzones: deadzones(in: mainDisplayFrame, spacing: deadzoneSpacing ?? spacing))
      if let match = try scan.resolve(direction, tiling: tiling, maxProbes: maxProbes, hitAt: hitAt) { return match }
      guard let resolveAXIdentity else { return nil }

      return try displayCenterFallback(from: anchor, candidates: candidates, direction: direction,
                                       displays: displays, resolveAXIdentity: resolveAXIdentity)
    }

    // A probe can skip a narrow accordion ribbon or land on a scroll column's overlay.
    private static func adjacentPane(
      from frame: CGRect, candidates: [Window], direction: Direction, displays: [CGRect],
    ) -> CGRect? {
      guard let source = display(containing: frame, among: displays) else { return nil }

      var nearest: CGRect?
      var distance = CGFloat.infinity
      for candidate in candidates {
        let pane = candidate.frame
        let aligned = direction.isHorizontal
          ? pane.minY == frame.minY && pane.height == frame.height
          : pane.minX == frame.minX && pane.width == frame.width
        guard aligned else { continue }

        let gap = direction.forwardGap(from: frame, to: pane)
        let offset = direction.isHorizontal ? abs(pane.midX - frame.midX) : abs(pane.midY - frame.midY)
        guard (pane.size == frame.size && offset < side) || (gap >= 0 && gap < side) else { continue }
        guard offset < distance, display(containing: pane, among: displays) == source else { continue }

        nearest = pane
        distance = offset
      }
      return nearest
    }

    private static func verifiedPane(
      _ pane: CGRect, candidates: [Window], direction: Direction, resolve: (Window) throws -> CGWindowID?,
    ) throws -> Match? {
      for candidate in candidates where candidate.frame == pane {
        try Task.checkCancellation()
        let resolved = try resolve(candidate)
        try Task.checkCancellation()
        if resolved == candidate.id {
          return .init(windowID: candidate.id, direction: direction, branch: .adjacentPane)
        }
      }
      return nil
    }

    private struct Scan {
      let frame: CGRect
      let candidates: [Window]
      let bounds: CGRect
      let displays: [CGRect]
      let sourceDisplay: CGRect?
      let spacing: CGFloat
      let deadzones: [CGRect]

      func resolve(
        _ direction: Direction, tiling: Tiling?, maxProbes: Int, hitAt: (CGPoint) throws -> CGWindowID?,
      ) throws -> Match? {
        var probe = initialProbe(from: frame, direction: direction)
        let tiling = displays.contains(where: { $0.intersects(probe) }) ? tiling : nil
        switch tiling {
        case .topLeft: probe.origin.x = frame.minX + spacing
        case .topRight: probe.origin.x = frame.maxX - spacing - side
        default: break
        }

        let initialDirection = direction
        var direction = initialDirection
        var visited = Set<Probe>()
        for _ in 0 ..< maxProbes {
          try Task.checkCancellation()
          probe.origin = direction.advance(probe.origin, by: side)
          guard valid(probe), direction.isInRange(probe, bounds: bounds, spacing: spacing),
                visited.insert(.init(x: probe.minX, y: probe.minY, direction: direction)).inserted else { break }

          let point = CGPoint(x: probe.midX, y: probe.midY)
          // The source ray can leave all displays when their edges are offset.
          // Do not hit-test there; the handoff ranks and resolves targets by ID.
          if let sourceDisplay, !sourceDisplay.contains(point) { break }
          let inDeadzone = deadzones.contains { $0.contains(point) }
          let eligible = inDeadzone ? candidates.filter {
            direction.accepts($0.frame, relativeTo: frame) && probe.intersects($0.frame)
          } : candidates
          // A clipped window can extend the search bounds past the display.
          // An off-display point is a miss, not an Accessibility hit-test error.
          if !eligible.isEmpty, displays.contains(where: { $0.contains(point) }) {
            let hit = try hitAt(point)
            try Task.checkCancellation()
            if let hit, eligible.contains(where: {
              $0.id == hit && (sourceDisplay == nil || display(containing: $0.frame, among: displays) == sourceDisplay)
            }) {
              return .init(windowID: hit, direction: direction, branch: inDeadzone ? .constrainedHit : .directHit)
            }
          }

          guard let display = displays.first(where: { $0.intersects(probe) }) else { break }

          if let tiling, direction.isPastEdge(probe, of: display) { direction = tiling.reroute(direction) }
        }
        return nil
      }
    }

    private static let side: CGFloat = 50

    private struct Probe: Hashable {
      let x: CGFloat
      let y: CGFloat
      let direction: Direction
    }

    private static func initialProbe(from frame: CGRect, direction: Direction) -> CGRect {
      let origin = switch direction {
      case .left: CGPoint(x: frame.minX - side, y: frame.minY)
      case .right: CGPoint(x: frame.maxX + side, y: frame.minY)
      case .up: CGPoint(x: frame.midX + side, y: frame.minY - side / 2)
      case .down: CGPoint(x: frame.midX - side, y: frame.minY)
      }
      return CGRect(origin: origin, size: CGSize(width: side, height: side))
    }

    private static func deadzones(in frame: CGRect?, spacing: CGFloat) -> [CGRect] {
      guard let frame, valid(frame), spacing.isFinite, spacing > 0 else { return [] }

      return [
        CGRect(x: frame.midX - spacing / 2, y: frame.minY, width: spacing, height: frame.height),
        CGRect(x: frame.minX, y: frame.midY, width: frame.width, height: spacing),
      ]
    }

    private static func valid(_ frame: CGRect) -> Bool {
      !frame.isInfinite && !frame.isNull && frame.size.width > 0 && frame.size.height > 0
        && frame.minX.isFinite && frame.maxX.isFinite
        && frame.minY.isFinite && frame.maxY.isFinite
    }
  }
}
