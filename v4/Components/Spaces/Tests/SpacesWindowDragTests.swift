import CoreGraphics
import Foundation
@testable import Spaces
import Testing

@MainActor
@Test func `Dock drag releases exactly once on success failure cancellation and quit`() async throws {
  await #expect(throws: Denied.self) {
    try await Spaces.Navigator.withDockDrag(
      42, send: { _, _ in Issue.record("Unexpected Dock message") },
      beforeSubmitting: { throw Denied() }, jump: { Issue.record("Unexpected jump") },
    )
  }
  for scenario in ["success", "failure", "cancel", "quit"] {
    var messages: [Int32] = []
    let task = Task {
      try await Spaces.Navigator.withDockDrag(42, send: { action, window in
        #expect(window == 42)
        messages.append(action)
      }, jump: {
        #expect(messages == [1])
        await #expect(throws: Spaces.Navigator.Failure.busy) {
          try await Spaces.Navigator.withDockDrag(43, send: { _, _ in Issue.record("Overlapping drag") }, jump: {})
        }
        switch scenario {
        case "failure": throw Spaces.Navigator.Failure.dragDestinationNotReached
        case "cancel":
          withUnsafeCurrentTask { $0?.cancel() }
          try Task.checkCancellation()
        case "quit": Spaces.Navigator.endDockDrag()
        default: break
        }
      })
    }
    switch scenario {
    case "failure": await #expect(throws: Spaces.Navigator.Failure.dragDestinationNotReached) { try await task.value }
    case "cancel": await #expect(throws: CancellationError.self) { try await task.value }
    default: try await task.value
    }
    #expect(messages == [1, 2])
  }
}

private struct Denied: Error {}

@MainActor
@Test(arguments: [false, true])
func `stale revision blocks pointer drag or releases an existing grab`(afterGrab: Bool) async {
  let original = CGPoint(x: 15, y: 20)
  var pointer = original
  var events: [CGEventType] = []
  await #expect(throws: Denied.self) {
    try await Spaces.Navigator.dragWindow(
      .init(point: CGPoint(x: 300, y: 50), dx: 6, gesture: false, signature: 123),
      pointer: { pointer },
      post: { event in
        events.append(event.type)
        pointer = event.location
      },
      grabbed: { _ in true },
      beforeSubmitting: {
        guard afterGrab, events.isEmpty else { throw Denied() }
      },
      jump: { Issue.record("Unexpected jump") },
    )
  }
  let cleanup: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseUp, .mouseMoved]
  #expect(events == (afterGrab ? cleanup : []))
  #expect(pointer == original)
}

@MainActor
@Test func `desktop drag waits for frame animation to settle`() async throws {
  let frame = CGRect(x: 10, y: 48, width: 2540, height: 1382)
  var samples = [frame.insetBy(dx: -9, dy: -5), frame.insetBy(dx: -3, dy: -2), frame, frame, frame]
  let settled = try await Spaces.Navigator.settledDragFrame {
    samples.isEmpty ? nil : samples.removeFirst()
  }
  #expect(settled == frame)
  #expect(samples.isEmpty)
  await #expect(throws: Spaces.Navigator.Failure.dragFrameMismatch) {
    try await Spaces.Navigator.settledDragFrame { nil }
  }
}

@Test func `desktop drag moves away from the nearest display edge`() {
  let display = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
  let frame = CGRect(x: -2540, y: 48, width: 2540, height: 1382)
  #expect(Spaces.Navigator.dragOffset(for: frame, in: display) == -6)
  #expect(Spaces.Navigator.dragOffset(for: frame.offsetBy(dx: -20, dy: 0), in: display) == 6)
}

@Test func `desktop drag accepts a clipped nudge but rejects jitter and resizing`() {
  let frame = CGRect(x: 10, y: 48, width: 1521, height: 1382)
  for dx: CGFloat in [-4, 0, 3, 4, 5, 6, 7, 8] {
    let moved = frame.offsetBy(dx: dx, dy: 0)
    #expect(Spaces.Navigator.confirmsDrag(from: frame, to: moved, dx: 6) == (4 ... 7).contains(dx))
    #expect(Spaces.Navigator.confirmsDrag(from: frame, to: frame.offsetBy(dx: -dx, dy: 0), dx: -6) == (4 ... 7)
      .contains(dx))
  }
  #expect(!Spaces.Navigator.confirmsDrag(from: frame, to: frame.offsetBy(dx: 4, dy: 2), dx: 6))
  #expect(!Spaces.Navigator.confirmsDrag(from: frame, to: CGRect(x: 14, y: 47, width: 1523, height: 1384), dx: 6))
}

@Test func `window move compatibility does not disable ordinary space switching`() {
  let previous = Spaces.Compatibility(version: .init(majorVersion: 27, minorVersion: 2, patchVersion: 1))
  #expect(previous.windowMove == .bridgeThenDrag)
  for minor in [3, 4] {
    let current = Spaces.Compatibility(version: .init(majorVersion: 27, minorVersion: minor, patchVersion: 0))
    #expect(current.supportsSpaces)
    #expect(current.windowMove == .dragOnly)
  }
  for major in [26, 28] {
    let unknown = Spaces.Compatibility(version: .init(majorVersion: major, minorVersion: 0, patchVersion: 0))
    #expect(!unknown.supportsSpaces)
    #expect(unknown.windowMove == .unsupported)
  }
}

@MainActor
@Test(arguments: [false, true], [false, true])
func `desktop drag restores only an undisturbed pointer`(interrupted: Bool, gesture: Bool) async throws {
  let original = CGPoint(x: 15, y: 20)
  let user = CGPoint(x: 70, y: 80)
  var pointer = original
  var events: [CGEventType] = []
  var jumped = false
  do {
    try await Spaces.Navigator.dragWindow(
      .init(point: CGPoint(x: 300, y: 50), dx: -6, gesture: gesture, signature: 123),
      pointer: { pointer },
      post: { event in
        if event.type == .leftMouseUp {
          #expect(event.location == (interrupted ? user : CGPoint(x: 294, y: 50)))
        }
        let flags: CGEventFlags = gesture && event.type != .mouseMoved ? [.maskControl, .maskCommand] : []
        #expect(event.flags == flags)
        events.append(event.type)
        pointer = interrupted && event.type == .leftMouseDragged ? user : event.location
      }, grabbed: { dx in pointer == CGPoint(x: 300 + dx, y: 50) }, jump: {
        #expect(events == [.leftMouseDown, .leftMouseDragged])
        jumped = true
      },
    )
  } catch Spaces.Navigator.Failure.dragPointerMoved {
    #expect(interrupted)
  }
  #expect(jumped == !interrupted)
  #expect(events.count(where: { $0 == .leftMouseUp }) == 1)
  #expect(pointer == (interrupted ? user : original))
}

@MainActor
@Test(arguments: [false, true])
func `desktop drag requires window movement and always releases`(grabbed: Bool) async throws {
  var events: [CGEventType] = []
  var jumps = 0
  let point = CGPoint(x: 120, y: 110)
  let original = CGPoint(x: 30, y: 40)
  var pointer = original
  do {
    try await Spaces.Navigator.dragWindow(
      .init(point: point, dx: 6, gesture: false, signature: 123), pointer: { pointer }, post: { event in
        #expect(event.getIntegerValueField(.eventSourceUserData) == 123)
        events.append(event.type)
        pointer = event.location
      }, grabbed: { _ in grabbed }, jump: {
        jumps += 1
        throw CancellationError()
      },
    )
    Issue.record("Expected failed grab or cancelled jump")
  } catch is CancellationError {
    #expect(grabbed)
  } catch Spaces.Navigator.Failure.dragGrabNotConfirmed {
    #expect(!grabbed)
  }
  #expect(jumps == (grabbed ? 1 : 0))
  #expect(events == [.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseUp, .mouseMoved])
  #expect(pointer == original)
}
