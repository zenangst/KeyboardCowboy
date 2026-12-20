import Carbon
import CoreGraphics
import Darwin
import Foundation
import OSLog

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
      case sourceChangedAfterWindowMove, dragShortcutUnavailable, dragReleased, dragSourceChanged,
           dragDestinationNotReached
      case dragPointUnavailable, dragPointerMoved, dragGrabNotConfirmed
      case dragFocusChanged, dragWindowTooSmall, dragWindowNotStandard, dragWindowNotMovable, dragFrameMismatch
      case dragMouseBusy, dragSecureInput, dragMembershipChanged
    }

    private var history = History()
    private var moving = false
    private let syntheticSignature: Int64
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
    public func move(_ navigation: Navigation) async throws -> Bool {
      guard !moving else { throw Failure.busy }
      guard supportedEffect(), let start = snapshotEffect() else { throw Failure.unavailable }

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

    public enum DragMode: Sendable { case dock, titleBar, gesture }

    /// Dock moves require target validation but no pointer hit test.
    public func moveWindow(
      _ window: CGWindowID,
      toDesktop number: Int,
      dragPoint: (@MainActor (CGRect, DragMode) async throws -> CGPoint?)? = nil
    ) async throws
      -> Bool {
      guard !moving else { throw Failure.busy }
      guard Spaces.compatibility.windowMove != .unsupported,
            let start = Spaces.snapshot() else { throw Failure.unavailable }
      guard let destination = start.route(toDesktop: number)?.id else { throw Failure.desktopNotFound }
      guard start.desktopIDs.contains(start.currentID), destination != start.currentID,
            Spaces.windowSpaceIDs(window) == [start.currentID] else { return false }
      guard Spaces.canPostSwipe else { throw Failure.permissionRequired }

      let wasVisible = Self.visibleFrame(window) != nil
      try Task.checkCancellation()
      guard Spaces.submitWindowMove(window, to: destination) else {
        guard let dragPoint, wasVisible else { throw Failure.unavailable }

        return try await moveByDragging(window, from: start, to: destination, dragPoint: dragPoint)
      }

      // A timeout after submission is not permission to drag the window again.
      moving = true
      defer { moving = false }
      try await waitForMembership(window, on: destination)
      guard let fresh = freshSnapshot(matching: start) else { throw Failure.sourceChangedAfterWindowMove }

      return try await jump(from: fresh, to: destination, recordsHistory: true)
    }

    private func waitForMembership(_ window: CGWindowID, on destination: UInt64) async throws {
      let clock = ContinuousClock()
      let deadline = clock.now + .seconds(1)
      while clock.now < deadline {
        try Task.checkCancellation()
        if Spaces.windowSpaceIDs(window) == [destination] { return }
        try await Task.sleep(for: .milliseconds(20))
      }
      throw Failure.windowMoveNotConfirmed
    }

    static func settledDragFrame(_ sample: () -> CGRect?) async throws -> CGRect {
      var previous: CGRect?
      var consecutive = 0
      for attempt in 0 ..< 13 {
        if attempt > 0 { try await Task.sleep(for: .milliseconds(20)) }
        try Task.checkCancellation()
        guard let frame = sample() else { throw Failure.dragFrameMismatch }

        consecutive = frame == previous ? consecutive + 1 : 1
        if consecutive == 3 { return frame }
        previous = frame
      }
      throw Failure.dragFrameMismatch
    }

    private func moveByDragging(
      _ window: CGWindowID,
      from start: Snapshot,
      to destination: UInt64,
      dragPoint: @MainActor (CGRect, DragMode) async throws -> CGPoint?
    ) async throws
      -> Bool {
      moving = true
      defer { moving = false }
      try Task.checkCancellation()
      let current = Spaces.currentInventory()
      guard current.spaceID == start.currentID, current.inventory.spaceGroups?.count == 1,
            let index = start.desktopIDs.firstIndex(of: destination), index < 16,
            let keys = dragShortcut(118 + Int32(index)) else { throw Failure.dragShortcutUnavailable }
      guard !Self.isDragging else { throw Failure.dragMouseBusy }
      guard !IsSecureEventInputEnabled() else { throw Failure.dragSecureInput }

      let frame = try await Self.settledDragFrame { Self.visibleFrame(window) }
      let dock = Self.dockMessage
      let gesture = dock == nil && UserDefaults.standard.bool(forKey: "NSWindowShouldDragOnGesture")
      let point = try await dragPoint(frame, dock != nil ? .dock : gesture ? .gesture : .titleBar)
      try Task.checkCancellation()
      guard !gesture || UserDefaults.standard.bool(forKey: "NSWindowShouldDragOnGesture")
      else { throw Failure.dragSourceChanged }
      guard Self.visibleFrame(window) == frame else { throw Failure.dragFrameMismatch }

      let fresh = Spaces.currentInventory()
      guard fresh.spaceID == start.currentID, fresh.inventory.spaceGroups?.count == 1,
            freshSnapshot(matching: start) != nil else { throw Failure.dragSourceChanged }
      guard Spaces.windowSpaceIDs(window) == [start.currentID] else { throw Failure.dragMembershipChanged }
      guard Spaces.canPostSwipe else { throw Failure.permissionRequired }
      guard !IsSecureEventInputEnabled() else { throw Failure.dragSecureInput }
      guard !Self.isDragging, !CGEventSource.buttonState(.combinedSessionState, button: .right),
            !CGEventSource.buttonState(.combinedSessionState, button: .center) else { throw Failure.dragMouseBusy }

      if let dock {
        try await Self.withDockDrag(window, send: dock) {
          _ = try await postDragShortcut(keys, on: start.displayID, to: destination)
          try await waitForMembership(window, on: destination)
        }
      } else {
        guard let point, frame.contains(point) else { throw Failure.dragPointUnavailable }

        try await moveByPointer(
          window,
          at: point,
          frame: frame,
          gesture: gesture,
          keys: keys,
          from: start,
          to: destination
        )
        try await waitForMembership(window, on: destination)
      }
      guard let end = Spaces.snapshot(),
            end.orderedIDs == start.orderedIDs else { throw Failure.dragDestinationNotReached }

      return history.recordJump(from: start, to: end, expectedID: destination)
    }

    private func moveByPointer(
      _ window: CGWindowID,
      at point: CGPoint,
      frame: CGRect,
      gesture: Bool,
      keys: [CGEvent],
      from start: Snapshot,
      to destination: UInt64
    ) async throws {
      var display = CGDirectDisplayID()
      var count: UInt32 = 0
      guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success,
            count == 1 else { throw Failure.dragPointUnavailable }

      let dx = Self.dragOffset(for: frame, in: CGDisplayBounds(display))
      var samples: [CGRect?] = []
      do {
        try await Self.dragWindow(
          at: point,
          dx: dx,
          gesture: gesture,
          signature: syntheticSignature,
          pointer: { CGEvent(source: nil)?.location },
          post: { $0.post(tap: .cghidEventTap) },
          grabbed: { dx in
            let moved = Self.visibleFrame(window)
            samples.append(moved)
            guard let moved,
                  Self.confirmsDrag(from: frame, to: moved, dx: dx) else { return false }

            return Spaces.windowSpaceIDs(window) == [start.currentID]
          }, jump: {
            guard try dragSource(matching: start).spaceGroups?.count == 1, Spaces.canPostSwipe,
                  !IsSecureEventInputEnabled() else { throw Failure.dragSourceChanged }

            _ = try await postDragShortcut(keys, on: start.displayID, to: destination)
          }
        )
      } catch {
        let deltas = samples.map { sample -> String in
          guard let sample else { return "missing" }

          return """
          \(sample.minX - frame.minX),\(sample.minY - frame.minY),\(sample.width - frame.width),\
          \(sample.height - frame.height)
          """
        }
        let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "WindowDrag")
        log
          .error(
            """
            Drag failed: gesture=\(gesture, privacy: .public) dx,dy,dw,\
            dh=\(deltas.joined(separator: ";"), privacy: .public)
            """
          )
        throw error
      }
    }

    private func freshSnapshot(matching start: Snapshot) -> Snapshot? {
      guard let fresh = snapshotEffect(), fresh.displayID == start.displayID, fresh.currentID == start.currentID,
            fresh.orderedIDs == start.orderedIDs else { return nil }

      return fresh
    }

    private func jump(from start: Snapshot, to destination: UInt64, recordsHistory: Bool) async throws -> Bool {
      guard permissionEffect() else { throw Failure.permissionRequired }

      try Task.checkCancellation()
      moving = true
      defer { moving = false }
      let end: Snapshot
      if let jumpEffect {
        end = try await jumpEffect(start, destination)
      } else if Self.isDragging {
        end = try await jumpDuringDrag(from: start, to: destination)
      } else {
        guard let swipe = Spaces.prepareJump(from: start, toSpace: destination, travel: .commit) else {
          throw Failure.unavailable
        }
        guard swipe.post() else { throw Failure.permissionRequired }

        end = try await waitForArrival(on: start.displayID, at: destination)
      }
      try Task.checkCancellation()
      guard end.displayID == start.displayID, end.currentID == destination else { throw Failure.destinationNotReached }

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
         index < 16, let keys = dragShortcut(118 + Int32(index)) {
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

    private func postDragShortcut(
      _ keys: [CGEvent],
      on displayID: String,
      to destination: UInt64
    ) async throws -> Snapshot {
      for key in keys { key.post(tap: .cghidEventTap) }
      return try await waitForArrival(on: displayID, at: destination, failure: .dragDestinationNotReached)
    }

    /// Dock swipe gestures are rejected during a drag; Mission Control's shortcuts preserve the grab.
    private func dragShortcut(_ shortcut: Int32) -> [CGEvent]? {
      typealias IsEnabled = @convention(c) (Int32) -> Bool
      typealias Read = @convention(c) (
        Int32,
        UnsafeMutablePointer<UInt16>,
        UnsafeMutablePointer<UInt16>,
        UnsafeMutablePointer<UInt32>
      ) -> Int32
      guard let library = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
        RTLD_LAZY | RTLD_LOCAL
      )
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
