import AccessibilitySystem
import AppKit

extension Operation {
  struct DirectionalFocus: Sendable {
    typealias Search = WindowFocus.DirectionalSearch

    let direction: Search.Direction
    let visibleFrames: [CGRect]
    let tiling: Search.Tiling?
    let spacing: CGFloat
    let mainDisplayFrame: CGRect?
    let deadzoneSpacing: CGFloat?
    let forwardOnly: Bool

    func callAsFunction(
      anchorID: CGWindowID, candidates: [WindowFocus.SpaceRing.Window],
      session: AccessibilitySystem.Session, isCurrent: @escaping () -> Bool,
    ) throws -> CGWindowID? {
      func checkpoint() throws -> Bool {
        try session.checkpoint()
        return isCurrent()
      }

      let owners = Dictionary(grouping: candidates, by: \.id)
      guard try checkpoint(), let anchors = owners[anchorID], anchors.count == 1, let anchor = anchors.first else {
        return nil
      }

      let windows = candidates.filter { owners[$0.id]?.count == 1 }.map { Search.Window(id: $0.id, frame: $0.frame) }
      let match = try Search.select(
        from: .init(id: anchorID, frame: anchor.frame), windows: windows, direction: direction,
        visibleFrames: visibleFrames, tiling: tiling, spacing: spacing, mainDisplayFrame: mainDisplayFrame,
        deadzoneSpacing: deadzoneSpacing, forwardOnly: forwardOnly,
        resolveAXIdentity: { candidate in
          guard try checkpoint(), let owner = owners[candidate.id]?.first?.owner else { return nil }

          return try Self.resolveCandidate {
            var found = false
            for window in try session.windows(in: owner) {
              guard try session.windowIDCandidate(for: window, ownedBy: owner, matching: candidate.id) != nil
              else { continue }
              guard !found else { return nil }

              // Some apps mirror each pane with a non-key system dialog.
              if candidates.contains(where: {
                $0.owner == owner && $0.id != candidate.id && $0.frame == candidate.frame
              }), try session.read(.subrole, of: window) == NSAccessibility.Subrole.systemDialog.rawValue {
                return nil
              }

              found = true
            }
            return found ? candidate.id : nil
          }
        },
        hitAt: { point in
          guard try checkpoint() else { return nil }

          return try Self.unavailableAsMiss {
            guard let window = try session.window(at: point) else { return nil }

            return try session.windowIDCandidate(for: window, ownedBy: session.processIdentifier(of: window))
          }
        },
      )
      return try checkpoint() ? match?.windowID : nil
    }

    static func resolveCandidate(_ read: () throws -> CGWindowID?) throws -> CGWindowID? {
      do {
        return try unavailableAsMiss(read)
      } catch let failure as AccessibilitySystem.Failure {
        guard failure.kind == .cannotComplete, failure.operation == "AXWindows" else { throw failure }

        // An unresponsive candidate cannot be verified. Keep scanning rather
        // than failing the direction command before a target is chosen.
        return nil
      }
    }

    private static func unavailableAsMiss(
      _ read: () throws -> CGWindowID?,
    ) throws -> CGWindowID? {
      do {
        return try read()
      } catch let failure as AccessibilitySystem.Failure {
        guard [.noValue, .attributeUnsupported, .invalidElement].contains(failure.kind) else { throw failure }

        return nil
      }
    }
  }
}
