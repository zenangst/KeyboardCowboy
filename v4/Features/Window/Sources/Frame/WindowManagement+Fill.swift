import AccessibilitySystem
import AppKit
import CoreGraphics

public extension WindowManagement {
  /// Fills the active application's focused window within the display's usable
  /// area, inset by `padding`. Does not enter native fullscreen or save a
  /// restore frame. Returns nil if no target can be verified. A move that
  /// already happened is not rolled back.
  @discardableResult
  static func fillFocusedWindow(
    in processIdentifier: pid_t, displays: [Display], padding: CGFloat = 0,
    expectedWindowID: CGWindowID? = nil,
    using accessibility: AccessibilitySystem.Client = .init(),
  ) async throws -> FrameResult? {
    let pid = processIdentifier
    guard let result = try await fillIdentifiedFocusedWindow(
      in: pid,
      displays: displays,
      padding: padding,
      using: accessibility,
      expectedWindowID: expectedWindowID
    )
    else { return nil }

    func currentFrame() -> CGRect? {
      guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }

      return compositorFrame(id: result.id, owner: pid)
    }
    func settled(at frame: CGRect, timeout: Duration) async throws -> CGRect? {
      try await FrameOperation.FrameSettling(origin: frame.origin, size: frame.size).whenSettled(
        timeout: timeout, sample: currentFrame, apply: { currentFrame() },
      )
    }

    let observed: CGRect?
    do {
      // An AX write can finish before the client window receives the new size.
      observed = try await settled(at: result.frame.requested, timeout: .milliseconds(300))
    } catch FramePlacementError.settlingTimedOut {
      // A size-constrained window need not reach the exact requested frame.
      // Reconcile its current AX frame with the compositor before returning.
      let actual = try await accessibility.withApplication(processIdentifier: pid) { session -> CGRect? in
        guard let window = try session.focusedWindow(), try session.windowIDCandidate(for: window) == result.id
        else { return nil }

        return try session.frame(of: window)
      }
      guard let actual else { return nil }

      do {
        observed = try await settled(at: actual, timeout: .seconds(1))
      } catch FramePlacementError.settlingTimedOut {
        throw FillError.settlingTimedOut
      }
    }
    return observed
      .map { FrameResult(original: result.frame.original, requested: result.frame.requested, observed: $0) }
  }

  internal static func fillIdentifiedFocusedWindow(
    in processIdentifier: pid_t, displays: [Display], padding: CGFloat, using accessibility: AccessibilitySystem.Client,
    expectedWindowID: CGWindowID? = nil,
    restoringFrom point: FillRestorePoint? = nil,
  ) async throws -> (id: CGWindowID, request: PlacementRequest, frame: FrameResult)? {
    let fill = try FrameOperation.Fill(displays: displays, padding: padding)
    guard !displays.isEmpty else { return nil }

    do {
      return try await placeIdentifiedFocusedWindow(
        in: processIdentifier,
        using: accessibility,
        expectedWindowID: expectedWindowID
      ) { id, original, onScreen in
        let launchDate = point == nil ? nil : NSRunningApplication(processIdentifier: processIdentifier)?.launchDate
        return fill.placement(
          in: processIdentifier,
          launchDate: launchDate,
          id: id,
          current: original,
          onScreen: onScreen,
          point: point
        )
      }
    } catch FramePlacementError.settlingTimedOut {
      throw FillError.settlingTimedOut
    }
  }

  enum FillError: Error, Equatable {
    case invalidPadding
    case settlingTimedOut
  }
}
