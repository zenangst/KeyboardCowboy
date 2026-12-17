import AccessibilitySystem
import CoreGraphics
import OSLog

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
    let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "Resize")
    log.notice("Resize chain: starting edge, remaining \(remaining.count, privacy: .public)")
    let placement = try await placeIdentifiedFocusedWindow(in: pid, using: accessibility) { id, original, onScreen in
      guard id == windowID else {
        log.notice("Resize chain: focused window changed")
        return nil
      }
      guard original == onScreen, previous == nil || previous == original else {
        log.notice("Resize chain: frame mismatch, AX agrees with compositor: \(original == onScreen, privacy: .public)")
        return nil
      }
      guard let next = nextResizeFrame(from: original, remaining: remaining, displays: displays) else {
        log.notice("Resize chain: geometry preflight rejected")
        return nil
      }

      return .place(next)
    }
    guard let frame = placement?.frame else {
      log.notice("Resize chain: placement unavailable")
      return nil
    }
    guard frame.observed == frame.requested else {
      log.notice("Resize chain: requested frame not observed")
      return nil
    }

    return try await FrameOperation.FrameSettling(origin: frame.requested.origin, size: frame.requested.size).whenSettled(
      sample: { compositorFrame(id: windowID, owner: pid) },
      apply: {
        try await accessibility.withApplication(processIdentifier: pid) { session in
          guard let window = try session.focusedWindow(), try session.windowIDCandidate(for: window) == windowID,
                try session.frame(of: window) == frame.requested, compositorFrame(id: windowID, owner: pid) == frame.requested
          else {
            log.notice("Resize chain: final window or frame verification failed")
            return nil
          }

          log.notice("Resize chain: edge verified")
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
