import CoreGraphics
import Darwin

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
      case sourceChangedAfterWindowMove, dragShortcutUnavailable, dragReleased, dragSourceChanged, dragDestinationNotReached
    }

    private var history = History()
    private var moving = false
    private let syntheticSignature: Int64

    public init(syntheticSignature: Int64 = 0) {
      self.syntheticSignature = syntheticSignature
    }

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
      guard let fresh = freshSnapshot(matching: start) else { throw Failure.sourceChangedAfterWindowMove }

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

      try Task.checkCancellation()
      moving = true
      defer { moving = false }
      let end: Snapshot
      if Self.isDragging {
        end = try await jumpDuringDrag(from: start, to: destination)
      } else {
        guard let swipe = Spaces.prepareJump(from: start, toSpace: destination, travel: .commit) else {
          throw Failure.unavailable
        }
        guard swipe.post() else { throw Failure.permissionRequired }

        end = try await waitForArrival(on: start.displayID, at: destination)
      }
      return !recordsHistory || history.recordJump(from: start, to: end, expectedID: destination)
    }

    private static var isDragging: Bool {
      CGEventSource.buttonState(.combinedSessionState, button: .left)
    }

    private func jumpDuringDrag(from start: Snapshot, to destination: UInt64) async throws -> Snapshot {
      guard let steps = start.distance(toSpace: destination), steps != 0 else { throw Failure.unavailable }

      let inventory = try dragSource(matching: start)
      // macOS numbers these shortcuts globally; our desktop numbers are per display.
      if inventory.spaceGroups?.count == 1, let index = start.desktopIDs.firstIndex(of: destination),
         index < 16, let keys = dragShortcut(118 + Int32(index))
      {
        return try await postDragShortcut(keys, on: start.displayID, to: destination)
      }
      guard let keys = dragShortcut(steps > 0 ? 81 : 79) else { throw Failure.dragShortcutUnavailable }

      let step = steps > 0 ? 1 : -1
      var current = start
      for index in stride(from: start.currentIndex + step, through: start.currentIndex + steps, by: step) {
        _ = try dragSource(matching: current)
        current = try await postDragShortcut(keys, on: start.displayID, to: start.orderedIDs[index])
      }
      return current
    }

    private func dragSource(matching start: Snapshot) throws -> Inventory {
      try Task.checkCancellation()
      guard Self.isDragging else { throw Failure.dragReleased }

      // The native shortcut targets the active display, not necessarily the pointer's display.
      let current = Spaces.currentInventory()
      guard current.spaceID == start.currentID, freshSnapshot(matching: start) != nil else {
        throw Failure.dragSourceChanged
      }

      return current.inventory
    }

    private func postDragShortcut(_ keys: [CGEvent], on displayID: String, to destination: UInt64) async throws -> Snapshot {
      for key in keys { key.post(tap: .cghidEventTap) }
      return try await waitForArrival(on: displayID, at: destination, failure: .dragDestinationNotReached)
    }

    /// Dock swipe gestures are rejected during a drag; Mission Control's shortcuts preserve the grab.
    private func dragShortcut(_ shortcut: Int32) -> [CGEvent]? {
      typealias IsEnabled = @convention(c) (Int32) -> Bool
      typealias Read = @convention(c) (Int32, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt16>,
                                       UnsafeMutablePointer<UInt32>) -> Int32
      guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL)
      else { return nil }

      defer { dlclose(library) }
      guard let enabled = dlsym(library, "SLSIsSymbolicHotKeyEnabled"),
            let read = dlsym(library, "SLSGetSymbolicHotKeyValue") else { return nil }

      var character: UInt16 = 0
      var key: UInt16 = 0
      var modifiers: UInt32 = 0
      guard unsafeBitCast(enabled, to: IsEnabled.self)(shortcut),
            unsafeBitCast(read, to: Read.self)(shortcut, &character, &key, &modifiers) == 0,
            key != UInt16.max,
            let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
            let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else { return nil }

      for event in [down, up] {
        event.flags = CGEventFlags(rawValue: UInt64(modifiers))
        event.setIntegerValueField(.eventSourceUserData, value: syntheticSignature)
      }
      return [down, up]
    }

    private func waitForArrival(
      on displayID: String, at destination: UInt64, failure: Failure = .destinationNotReached,
    ) async throws -> Snapshot {
      let clock = ContinuousClock()
      let deadline = clock.now + .seconds(2)
      var arrival: ContinuousClock.Instant?
      while clock.now < deadline {
        if let end = Spaces.snapshot(displayID: displayID), end.currentID == destination {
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
