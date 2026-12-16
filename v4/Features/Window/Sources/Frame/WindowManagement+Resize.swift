import AccessibilitySystem
import CoreGraphics

public extension WindowManagement {
  enum ResizeChange: Sendable {
    case grow, shrink
  }

  enum ResizeConstraint: Sendable {
    case unconstrained
    case visibleArea(displays: [Display], padding: CGFloat = 0)
  }

  enum ResizeError: Error, Equatable {
    case invalidDistance, invalidPadding
  }

  typealias ResizeStep = (change: ResizeChange, direction: Direction, distance: CGFloat, padding: CGFloat)

  /// Validate the remaining path before changing one edge. Never continue from an app-clamped frame.
  static func resizeNextEdge(
    in pid: pid_t, windowID: CGWindowID, previous: CGRect?, remaining: [ResizeStep],
    displays: [Display], using accessibility: AccessibilitySystem.Client,
  ) async throws -> CGRect? {
    let placement = try await placeIdentifiedFocusedWindow(in: pid, using: accessibility) { id, original, onScreen in
      guard id == windowID, original == onScreen, previous == nil || previous == original else { return nil }

      return nextResizeFrame(from: original, remaining: remaining, displays: displays).map(PlacementRequest.place)
    }
    guard let frame = placement?.frame, frame.observed == frame.requested else { return nil }

    return try await FrameOperation.FrameSettling(origin: frame.requested.origin, size: frame.requested.size).whenSettled(
      sample: { compositorFrame(id: windowID, owner: pid) },
      apply: {
        try await accessibility.withApplication(processIdentifier: pid) { session in
          guard let window = try session.focusedWindow(), try session.windowIDCandidate(for: window) == windowID,
                try session.frame(of: window) == frame.requested, compositorFrame(id: windowID, owner: pid) == frame.requested else { return nil }

          return frame.requested
        }
      },
    )
  }

  /// Resizes the specified edges of the active app's focused window by points
  /// per axis. The requested frame preserves the opposite edges; the observed
  /// frame can differ if the app enforces size limits. A constrained resize
  /// requires the existing window to fit inside the selected padded area.
  @discardableResult
  static func resizeFocusedWindow(
    in processIdentifier: pid_t, change: ResizeChange, direction: Direction, distance: CGFloat,
    constraint: ResizeConstraint = .unconstrained,
    expectedWindowID: CGWindowID? = nil,
    using accessibility: AccessibilitySystem.Client = .init(),
  ) async throws -> FrameResult? {
    let operation = try FrameOperation.Resize(change: change, direction: direction, distance: distance, constraint: constraint)
    return try await placeIdentifiedFocusedWindow(in: processIdentifier, using: accessibility) { id, original, _ in
      guard expectedWindowID == nil || id == expectedWindowID else { return nil }

      return operation.requestedFrame(for: original).map(PlacementRequest.place)
    }?.frame
  }
}

extension WindowManagement {
  static func nextResizeFrame(from original: CGRect, remaining: [ResizeStep], displays: [Display]) -> CGRect? {
    var current = original
    var first: CGRect?
    for step in remaining {
      guard let operation = try? FrameOperation.Resize(change: step.change, direction: step.direction, distance: step.distance,
                                                       constraint: .visibleArea(displays: displays, padding: step.padding)),
        let next = operation.requestedFrame(for: current),
        abs(next.width - current.width) + abs(next.height - current.height) == step.distance else { return nil }

      if first == nil { first = next }
      current = next
    }
    return first
  }
}
