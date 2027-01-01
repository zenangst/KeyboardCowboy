import Carbon
import CoreGraphics
import Darwin
import Foundation
import OSLog

extension Spaces.Navigator {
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

  func moveByDragging(
    _ window: CGWindowID,
    from start: Spaces.Snapshot,
    to destination: UInt64,
    beforeSubmitting: (() throws -> Void)?,
    dragPoint: @MainActor (CGRect, DragMode) async throws -> CGPoint?,
  ) async throws -> Bool {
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

    try validateDragSource(window, from: start)

    if let dock {
      try await Self.withDockDrag(window, send: dock, beforeSubmitting: beforeSubmitting) {
        try beforeSubmitting?()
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
        route: .init(keys: keys, start: start, destination: destination, beforeSubmitting: beforeSubmitting),
      )
      try await waitForMembership(window, on: destination)
    }
    guard let end = Spaces.snapshot(),
          end.orderedIDs == start.orderedIDs else { throw Failure.dragDestinationNotReached }

    return history.recordJump(from: start, to: end, expectedID: destination)
  }

  private func validateDragSource(_ window: CGWindowID, from start: Spaces.Snapshot) throws {
    let fresh = Spaces.currentInventory()
    guard fresh.spaceID == start.currentID, fresh.inventory.spaceGroups?.count == 1,
          freshSnapshot(matching: start) != nil else { throw Failure.dragSourceChanged }
    guard Spaces.windowSpaceIDs(window) == [start.currentID] else { throw Failure.dragMembershipChanged }
    guard Spaces.canPostSwipe else { throw Failure.permissionRequired }
    guard !IsSecureEventInputEnabled() else { throw Failure.dragSecureInput }
    guard !Self.isDragging, !CGEventSource.buttonState(.combinedSessionState, button: .right),
          !CGEventSource.buttonState(.combinedSessionState, button: .center) else { throw Failure.dragMouseBusy }
  }

  private struct DragRoute {
    let keys: [CGEvent]
    let start: Spaces.Snapshot
    let destination: UInt64
    let beforeSubmitting: (() throws -> Void)?
  }

  private func moveByPointer(
    _ window: CGWindowID,
    at point: CGPoint,
    frame: CGRect,
    gesture: Bool,
    route: DragRoute,
  ) async throws {
    let start = route.start
    var display = CGDirectDisplayID()
    var count: UInt32 = 0
    guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success,
          count == 1 else { throw Failure.dragPointUnavailable }

    let dx = Self.dragOffset(for: frame, in: CGDisplayBounds(display))
    var samples: [CGRect?] = []
    do {
      try await Self.dragWindow(
        .init(point: point, dx: dx, gesture: gesture, signature: syntheticSignature),
        pointer: { CGEvent(source: nil)?.location },
        post: { $0.post(tap: .cghidEventTap) },
        grabbed: { dx in
          let moved = Self.visibleFrame(window)
          samples.append(moved)
          guard let moved,
                Self.confirmsDrag(from: frame, to: moved, dx: dx) else { return false }

          return Spaces.windowSpaceIDs(window) == [start.currentID]
        }, beforeSubmitting: route.beforeSubmitting, jump: {
          guard try dragSource(matching: start).spaceGroups?.count == 1, Spaces.canPostSwipe,
                !IsSecureEventInputEnabled() else { throw Failure.dragSourceChanged }

          _ = try await postDragShortcut(route.keys, on: start.displayID, to: route.destination)
        },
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
          """,
        )
      throw error
    }
  }

  static var isDragging: Bool {
    CGEventSource.buttonState(.combinedSessionState, button: .left)
  }

  func jumpDuringDrag(
    from start: Spaces.Snapshot, to destination: UInt64, beforeSubmitting: (() throws -> Void)?,
  ) async throws -> Spaces.Snapshot {
    guard let steps = start.distance(toSpace: destination), steps != 0 else { throw Failure.unavailable }

    let inventory = try dragSource(matching: start)
    // macOS numbers these shortcuts globally; our desktop numbers are per display.
    let index = inventory.spaceGroups?.count == 1 ? start.desktopIDs.firstIndex(of: destination) : nil
    if let index, index < 16, let keys = dragShortcut(118 + Int32(index)) {
      try beforeSubmitting?()
      return try await postDragShortcut(keys, on: start.displayID, to: destination)
    }
    guard let keys = dragShortcut(steps > 0 ? 81 : 79) else { throw Failure.dragShortcutUnavailable }

    let step = steps > 0 ? 1 : -1
    var current = start
    for index in stride(from: start.currentIndex + step, through: start.currentIndex + steps, by: step) {
      _ = try dragSource(matching: current)
      try beforeSubmitting?()
      current = try await postDragShortcut(keys, on: start.displayID, to: start.orderedIDs[index])
    }
    return current
  }

  private func dragSource(matching start: Spaces.Snapshot) throws -> Spaces.Inventory {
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
    to destination: UInt64,
  ) async throws -> Spaces.Snapshot {
    for key in keys { key.post(tap: .cghidEventTap) }
    return try await Self.waitForArrival(on: displayID, at: destination, failure: .dragDestinationNotReached)
  }

  /// Dock swipe gestures are rejected during a drag; Mission Control's shortcuts preserve the grab.
  private func dragShortcut(_ shortcut: Int32) -> [CGEvent]? {
    typealias IsEnabled = @convention(c) (Int32) -> Bool
    typealias Read = @convention(c) (
      Int32,
      UnsafeMutablePointer<UInt16>,
      UnsafeMutablePointer<UInt16>,
      UnsafeMutablePointer<UInt32>,
    ) -> Int32
    guard let library = dlopen(
      "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
      RTLD_LAZY | RTLD_LOCAL,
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
}
