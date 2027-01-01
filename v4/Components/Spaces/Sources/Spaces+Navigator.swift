import Carbon
import CoreGraphics
import Darwin
import Foundation

public extension Spaces {
  enum Navigation: Sendable {
    case adjacent(Direction, wrap: Bool = false)
    case desktop(Int)
    case back
  }

  @MainActor
  final class Navigator {
    private static let arrivalSampleInterval: Duration = .milliseconds(10)
    /// Still check for a transient landing, without making each keypress wait 200 ms.
    private static let arrivalStability: Duration = .milliseconds(35)

    public enum Failure: Error {
      case unavailable, permissionRequired, busy, desktopNotFound, destinationNotReached, windowMoveNotConfirmed
      case sourceChangedAfterWindowMove, dragShortcutUnavailable, dragReleased, dragSourceChanged,
           dragDestinationNotReached
      case dragPointUnavailable, dragPointerMoved, dragGrabNotConfirmed
      case dragFocusChanged, dragWindowTooSmall, dragWindowNotStandard, dragWindowNotMovable, dragFrameMismatch
      case dragMouseBusy, dragSecureInput, dragMembershipChanged
    }

    var history = History()
    var moving = false
    let syntheticSignature: Int64
    private let snapshotEffect: @MainActor () -> Snapshot?
    private let supportedEffect: @MainActor () -> Bool
    private let permissionEffect: @MainActor () -> Bool
    private let jumpEffect: (@MainActor (Snapshot, UInt64) async throws -> Snapshot)?

    public init(syntheticSignature: Int64 = 0) {
      self.syntheticSignature = syntheticSignature
      snapshotEffect = { Spaces.snapshot() }
      supportedEffect = { Spaces.isSupported }
      permissionEffect = { Spaces.canPostSwipe }
      jumpEffect = nil
    }

    /// Test seam for the navigation state machine; production callers use native effects.
    init(
      snapshot: @escaping @MainActor () -> Snapshot?,
      isSupported: @escaping @MainActor () -> Bool = { true },
      canPostSwipe: @escaping @MainActor () -> Bool = { true },
      jump: @escaping @MainActor (Snapshot, UInt64) async throws -> Snapshot,
    ) {
      syntheticSignature = 0
      snapshotEffect = snapshot
      supportedEffect = isSupported
      permissionEffect = canPostSwipe
      jumpEffect = jump
    }

    /// Reads a fresh starting point and updates Back history only on confirmed arrival.
    public func move(
      _ navigation: Navigation, beforeSubmitting: (() throws -> Void)? = nil, onSwipePosted: () -> Void = {},
    ) async throws -> Bool {
      guard !moving else { throw Failure.busy }
      guard supportedEffect(), let start = snapshotEffect() else { throw Failure.unavailable }

      let destination: UInt64?
      switch navigation {
      case let .adjacent(direction, wrap): destination = start.adjacent(to: direction, wrap: wrap)
      case let .desktop(number):
        guard let route = start.route(toDesktop: number) else { throw Failure.desktopNotFound }

        destination = route.id
      case .back: destination = history.previousSpace(in: start)
      }
      guard let destination, destination != start.currentID else { return false }

      return try await jump(
        from: start, to: destination, recordsHistory: true, beforeSubmitting: beforeSubmitting,
        onSwipePosted: onSwipePosted,
      )
    }

    /// Reveals a specific Space without changing the independent Space Back history.
    public func reveal(
      _ destination: UInt64, from start: Snapshot, allowDrag: Bool = true, beforeSubmitting: (() throws -> Void)? = nil,
    ) async throws -> Bool {
      guard !moving else { throw Failure.busy }
      guard let fresh = freshSnapshot(matching: start) else { return false }
      guard destination != fresh.currentID else { return true }

      return try await jump(
        from: fresh, to: destination, recordsHistory: false, allowDrag: allowDrag, beforeSubmitting: beforeSubmitting,
      )
    }

    public enum DragMode: Sendable { case dock, titleBar, gesture }

    /// Dock moves require target validation but no pointer hit test.
    public func moveWindow(
      _ window: CGWindowID,
      toDesktop number: Int,
      beforeSubmitting: (() throws -> Void)? = nil,
      dragPoint: (@MainActor (CGRect, DragMode) async throws -> CGPoint?)? = nil,
    ) async throws -> Bool {
      guard !moving else { throw Failure.busy }
      guard Spaces.compatibility.windowMove != .unsupported,
            let start = Spaces.snapshot() else { throw Failure.unavailable }
      guard let destination = start.route(toDesktop: number)?.id else { throw Failure.desktopNotFound }
      guard start.desktopIDs.contains(start.currentID), destination != start.currentID,
            Spaces.windowSpaceIDs(window) == [start.currentID] else { return false }
      guard Spaces.canPostSwipe else { throw Failure.permissionRequired }

      let wasVisible = Self.visibleFrame(window) != nil
      try Task.checkCancellation()
      guard try Spaces.submitWindowMove(window, to: destination, beforeSubmitting: { try beforeSubmitting?() }) else {
        guard let dragPoint, wasVisible else { throw Failure.unavailable }

        return try await moveByDragging(
          window, from: start, to: destination, beforeSubmitting: beforeSubmitting, dragPoint: dragPoint,
        )
      }

      // A timeout after submission is not permission to drag the window again.
      moving = true
      defer { moving = false }
      try await waitForMembership(window, on: destination)
      guard let fresh = freshSnapshot(matching: start) else { throw Failure.sourceChangedAfterWindowMove }

      return try await jump(from: fresh, to: destination, recordsHistory: true, beforeSubmitting: beforeSubmitting)
    }

    func waitForMembership(_ window: CGWindowID, on destination: UInt64) async throws {
      let clock = ContinuousClock()
      let deadline = clock.now + .seconds(1)
      while clock.now < deadline {
        try Task.checkCancellation()
        if Spaces.windowSpaceIDs(window) == [destination] { return }
        try await Task.sleep(for: .milliseconds(20))
      }
      throw Failure.windowMoveNotConfirmed
    }

    func freshSnapshot(matching start: Snapshot) -> Snapshot? {
      guard let fresh = snapshotEffect(), fresh.displayID == start.displayID, fresh.currentID == start.currentID,
            fresh.orderedIDs == start.orderedIDs else { return nil }

      return fresh
    }

    private func jump(
      from start: Snapshot, to destination: UInt64, recordsHistory: Bool, allowDrag: Bool = true,
      beforeSubmitting: (() throws -> Void)? = nil,
      onSwipePosted: () -> Void = {},
    ) async throws -> Bool {
      guard permissionEffect() else { throw Failure.permissionRequired }

      try Task.checkCancellation()
      moving = true
      defer { moving = false }
      let end: Snapshot
      if let jumpEffect {
        try beforeSubmitting?()
        onSwipePosted()
        end = try await jumpEffect(start, destination)
      } else if Self.isDragging {
        guard allowDrag else { throw Failure.dragMouseBusy }

        end = try await jumpDuringDrag(from: start, to: destination, beforeSubmitting: beforeSubmitting)
      } else {
        guard let swipe = Spaces.prepareJump(from: start, toSpace: destination, travel: .commit) else {
          throw Failure.unavailable
        }

        try beforeSubmitting?()
        guard swipe.post() else { throw Failure.permissionRequired }

        onSwipePosted()
        end = try await Self.waitForArrival(on: start.displayID, at: destination)
      }
      try Task.checkCancellation()
      guard end.displayID == start.displayID, end.currentID == destination else { throw Failure.destinationNotReached }

      return !recordsHistory || history.recordJump(from: start, to: end, expectedID: destination)
    }

    static func waitForArrival(
      on displayID: String, at destination: UInt64, failure: Failure = .destinationNotReached,
      sample: @MainActor (String) async -> Snapshot? = { Spaces.snapshot(displayID: $0) },
    ) async throws -> Snapshot {
      let clock = ContinuousClock()
      let deadline = clock.now + .seconds(2)
      var arrival: ContinuousClock.Instant?
      while clock.now < deadline {
        if let end = await sample(displayID), end.currentID == destination {
          let now = clock.now
          if let arrival, now - arrival >= Self.arrivalStability { return end }

          if arrival == nil { arrival = now }
        } else {
          arrival = nil
        }
        try await Task.sleep(for: Self.arrivalSampleInterval)
      }
      throw failure
    }
  }
}
