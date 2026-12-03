import CoreGraphics

public extension Spaces {
  enum Navigation: Sendable {
    case adjacent(Direction, wrap: Bool = false)
    case desktop(Int)
    case back
  }

  @MainActor
  final class Navigator {
    private static let arrivalSampleInterval: Duration = .milliseconds(10)
    // Still check for a transient landing, without making each keypress wait 200 ms.
    private static let arrivalStability: Duration = .milliseconds(35)

    public enum Failure: Error {
      case unavailable, permissionRequired, busy, desktopNotFound, destinationNotReached, windowMoveNotConfirmed
    }

    private var history = History()
    private var moving = false

    public init() {}

    /// Reads a fresh starting point and updates Back history only on confirmed arrival.
    public func move(_ navigation: Navigation) async throws -> Bool {
      guard !moving else { throw Failure.busy }
      guard Spaces.isSupported, let start = Spaces.snapshot() else { throw Failure.unavailable }

      let destination: UInt64?
      switch navigation {
      case .adjacent(let direction, let wrap): destination = start.adjacent(to: direction, wrap: wrap)
      case .desktop(let number):
        guard let route = start.route(toDesktop: number) else { throw Failure.desktopNotFound }

        destination = route.id
      case .back: destination = history.previousSpace(in: start)
      }
      guard let destination, destination != start.currentID else { return false }

      return try await jump(from: start, to: destination, recordsHistory: true)
    }

    /// Reveals a specific Space without changing the independent Space Back history.
    public func reveal(_ destination: UInt64, from start: Snapshot) async throws -> Bool {
      guard !moving else { throw Failure.busy }
      guard let fresh = freshSnapshot(matching: start) else { return false }
      guard destination != fresh.currentID else { return true }

      return try await jump(from: fresh, to: destination, recordsHistory: false)
    }

    /// Moves a window on the pointer's display, then follows only a confirmed move.
    public func moveWindow(_ window: CGWindowID, toDesktop number: Int) async throws -> Bool {
      guard !moving else { throw Failure.busy }
      guard Spaces.isSupported, let start = Spaces.snapshot() else { throw Failure.unavailable }
      guard let destination = start.route(toDesktop: number)?.id else { throw Failure.desktopNotFound }
      guard start.desktopIDs.contains(start.currentID), destination != start.currentID,
            Spaces.windowSpaceIDs(window) == [start.currentID] else { return false }
      guard Spaces.canPostSwipe else { throw Failure.permissionRequired }

      try await confirmWindowMove(window, to: destination)
      guard let fresh = freshSnapshot(matching: start) else { throw Failure.destinationNotReached }

      return try await jump(from: fresh, to: destination, recordsHistory: true)
    }

    private func confirmWindowMove(_ window: CGWindowID, to destination: UInt64) async throws {
      try Task.checkCancellation()
      moving = true
      defer { moving = false }
      guard Spaces.submitWindowMove(window, to: destination) else { throw Failure.unavailable }

      let clock = ContinuousClock()
      let deadline = clock.now + .seconds(1)
      while clock.now < deadline {
        try Task.checkCancellation()
        if Spaces.windowSpaceIDs(window) == [destination] { return }
        try await Task.sleep(for: .milliseconds(20))
      }
      throw Failure.windowMoveNotConfirmed
    }

    private func freshSnapshot(matching start: Snapshot) -> Snapshot? {
      guard let fresh = Spaces.snapshot(), fresh.displayID == start.displayID, fresh.currentID == start.currentID,
            fresh.orderedIDs == start.orderedIDs else { return nil }

      return fresh
    }

    private func jump(from start: Snapshot, to destination: UInt64, recordsHistory: Bool) async throws -> Bool {
      guard Spaces.canPostSwipe else { throw Failure.permissionRequired }
      guard let swipe = Spaces.prepareJump(from: start, toSpace: destination, travel: .commit) else {
        throw Failure.unavailable
      }

      try Task.checkCancellation()
      moving = true
      defer { moving = false }
      guard swipe.post() else { throw Failure.permissionRequired }

      let clock = ContinuousClock()
      let deadline = clock.now + .seconds(2)
      var arrival: ContinuousClock.Instant?
      while clock.now < deadline {
        if let end = Spaces.snapshot(displayID: start.displayID), end.currentID == destination {
          let now = clock.now
          if let arrival, now - arrival >= Self.arrivalStability {
            return !recordsHistory || history.recordJump(from: start, to: end, expectedID: destination)
          }
          if arrival == nil { arrival = now }
        } else {
          arrival = nil
        }
        try await Task.sleep(for: Self.arrivalSampleInterval)
      }
      throw Failure.destinationNotReached
    }
  }
}
