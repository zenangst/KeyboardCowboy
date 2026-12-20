import CoreGraphics
import Foundation
@testable import Spaces
import Testing

@MainActor
@Test func `Dock drag releases exactly once on success failure cancellation and quit`() async throws {
  for scenario in ["success", "failure", "cancel", "quit"] {
    var messages: [Int32] = []
    let task = Task {
      try await Spaces.Navigator.withDockDrag(42, send: { action, window in
        #expect(window == 42)
        messages.append(action)
      }) {
        #expect(messages == [1])
        await #expect(throws: Spaces.Navigator.Failure.busy) {
          try await Spaces.Navigator.withDockDrag(43, send: { _, _ in Issue.record("Overlapping drag") }) {}
        }
        switch scenario {
        case "failure": throw Spaces.Navigator.Failure.dragDestinationNotReached
        case "cancel":
          withUnsafeCurrentTask { $0?.cancel() }
          try Task.checkCancellation()
        case "quit": Spaces.Navigator.endDockDrag()
        default: break
        }
      }
    }
    switch scenario {
    case "failure": await #expect(throws: Spaces.Navigator.Failure.dragDestinationNotReached) { try await task.value }
    case "cancel": await #expect(throws: CancellationError.self) { try await task.value }
    default: try await task.value
    }
    #expect(messages == [1, 2])
  }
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
      at: CGPoint(x: 300, y: 50),
      dx: -6,
      gesture: gesture,
      signature: 123,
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
      }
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
    try await Spaces.Navigator.dragWindow(at: point, dx: 6, signature: 123, pointer: { pointer }, post: { event in
      #expect(event.getIntegerValueField(.eventSourceUserData) == 123)
      events.append(event.type)
      pointer = event.location
    }, grabbed: { _ in grabbed }, jump: {
      jumps += 1
      throw CancellationError()
    })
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

@Test func adjacentSpacesWrapOnlyAtAnEdgeAndOnlyWhenRequested() throws {
  func snapshot(_ current: Int, ids: [Int] = [100, 500, 300]) throws -> Spaces.Snapshot {
    try #require(Spaces.Snapshot(row: [
      "Display Identifier": "Main", "Current Space": ["id64": current],
      "Spaces": ids.map { ["id64": $0, "type": 0] },
    ]))
  }

  let first = try snapshot(100)
  let last = try snapshot(300)
  #expect(first.adjacent(to: .previous) == nil)
  #expect(last.adjacent(to: .next) == nil)
  #expect(first.adjacent(to: .previous, wrap: true) == 300)
  #expect(last.adjacent(to: .next, wrap: true) == 100)
  #expect(first.adjacent(to: .next, wrap: true) == 500)
  #expect(last.adjacent(to: .previous, wrap: true) == 500)
  let only = try snapshot(100, ids: [100])
  #expect(only.adjacent(to: .next, wrap: true) == nil)
  #expect(only.adjacent(to: .previous, wrap: true) == nil)
}

@Test func lastSpaceTogglesOnlyConfirmedJumpsOnTheSameDisplay() throws {
  func snapshot(_ id: Int, display: String = "Main", ids: [Int] = [10, 20, 30]) throws -> Spaces.Snapshot {
    try #require(Spaces.Snapshot(row: [
      "Display Identifier": display, "Current Space": ["id64": id],
      "Spaces": ids.map { ["id64": $0, "type": 0] },
    ]))
  }
  let first = try snapshot(10)
  let middle = try snapshot(20)
  let third = try snapshot(30)
  let otherDisplay = try snapshot(30, display: "A1111111-1111-1111-1111-111111111111")
  let deleted = try snapshot(30, ids: [20, 30])
  var history = Spaces.History()
  func record(_ from: Spaces.Snapshot, _ to: Spaces.Snapshot, _ expected: UInt64) -> Bool {
    history.recordJump(from: from, to: to, expectedID: expected)
  }
  #expect(history.previousSpace(in: first) == nil)
  #expect(!record(first, middle, 30))
  #expect(history.previousSpace(in: middle) == nil)
  #expect(!record(first, otherDisplay, 30))
  #expect(record(first, third, 30))
  #expect(history.previousSpace(in: third) == 10)
  #expect(history.previousSpace(in: otherDisplay) == nil)
  #expect(history.previousSpace(in: deleted) == nil)
  #expect(record(third, first, 10))
  #expect(history.previousSpace(in: first) == 30)
  #expect(record(first, third, 30))
  #expect(history.previousSpace(in: third) == 10)
}

@Test func dockSwipeFindsCurrentSpaceAndNeighbors() throws {
  let row: [String: Any] = [
    "Display Identifier": "Main",
    "Current Space": ["id64": 20],
    "Spaces": [["id64": 50, "type": 0], ["id64": 20, "type": 4], ["id64": 70, "type": 0]],
  ]
  let spaces = try #require(Spaces.Snapshot(row: row))
  #expect(spaces.currentIndex == 1)
  #expect(spaces.currentID == 20)
  #expect(spaces.adjacent(to: .previous) == 50)
  #expect(spaces.adjacent(to: .next) == 70)
  #expect(spaces.route(toDesktop: 1)?.steps == -1)
  #expect(spaces.route(toDesktop: 2)?.steps == 1)
  #expect(spaces.route(toDesktop: 3) == nil)
  var changed = row
  changed["Current Space"] = ["ManagedSpaceID": 50]
  #expect(Spaces.Snapshot(row: changed)?.adjacent(to: .previous) == nil)
  #expect(Spaces.Snapshot(row: changed)?.route(toDesktop: 1)?.steps == 0)
  #expect(Spaces.Snapshot(row: changed)?.route(toDesktop: 2)?.steps == 2)
  changed["Current Space"] = ["ManagedSpaceID": 80]
  #expect(Spaces.Snapshot(row: changed) == nil)
}

@MainActor
@Test func `navigator injected effects exercise confirmed history and boundaries`() async throws {
  func snapshot(_ current: Int, ids: [Int] = [10, 20, 30]) throws -> Spaces.Snapshot {
    try #require(Spaces.Snapshot(row: [
      "Display Identifier": "Main", "Current Space": ["id64": current],
      "Spaces": ids.map { ["id64": $0, "type": 0] },
    ]))
  }
  let first = try snapshot(10)
  let middle = try snapshot(20)
  let last = try snapshot(30)
  var current = first
  var jumps: [(UInt64, UInt64)] = []
  let navigator = Spaces.Navigator(snapshot: { current }, jump: { start, destination in
    jumps.append((start.currentID, destination))
    current = try #require([first, middle, last].first { $0.currentID == destination })
    return current
  })

  #expect(try await navigator.move(.adjacent(.next)))
  #expect(try await navigator.move(.adjacent(.next)))
  #expect(try await navigator.move(.back))
  #expect(try await navigator.move(.back))
  #expect(jumps.map(\.0) == [10, 20, 30, 20])
  #expect(jumps.map(\.1) == [20, 30, 20, 30])
  #expect(try await !(navigator.move(.adjacent(.next))))
  #expect(jumps.count == 4)

  let unavailableNavigator = Spaces.Navigator(snapshot: { nil }, jump: { _, _ in
    Issue.record("Unavailable topology must not jump")
    return first
  })
  await #expect(throws: Spaces.Navigator.Failure.unavailable) {
    try await unavailableNavigator.move(.adjacent(.next))
  }
  let boundary = try snapshot(10, ids: [10])
  let boundaryNavigator = Spaces.Navigator(snapshot: { boundary }, jump: { _, _ in
    Issue.record("A known boundary must not jump")
    return boundary
  })
  #expect(try await !(boundaryNavigator.move(.adjacent(.next))))
}

@MainActor
@Test func `navigator does not record unconfirmed jump and rejects busy or unpermitted work`() async throws {
  func snapshot(_ current: Int) throws -> Spaces.Snapshot {
    try #require(Spaces.Snapshot(row: [
      "Display Identifier": "Main", "Current Space": ["id64": current],
      "Spaces": [10, 20, 30].map { ["id64": $0, "type": 0] },
    ]))
  }
  let first = try snapshot(10)
  let middle = try snapshot(20)
  var current = first
  var finishJump: (@MainActor () -> Void)?
  let navigator = Spaces.Navigator(snapshot: { current }, jump: { _, _ in
    await withCheckedContinuation { continuation in
      finishJump = { continuation.resume() }
    }
    current = middle
    return middle
  })
  let task = Task { try await navigator.move(.adjacent(.next)) }
  while finishJump == nil { await Task.yield() }
  await #expect(throws: Spaces.Navigator.Failure.busy) {
    try await navigator.move(.adjacent(.next))
  }
  finishJump?()
  #expect(try await task.value)

  current = first
  var submitted = 0
  let unexpected = try snapshot(30)
  let unconfirmed = Spaces.Navigator(snapshot: { current }, jump: { _, _ in
    submitted += 1
    return unexpected
  })
  await #expect(throws: Spaces.Navigator.Failure.destinationNotReached) {
    try await unconfirmed.move(.adjacent(.next))
  }
  #expect(submitted == 1)
  await #expect(throws: Spaces.Navigator.Failure.destinationNotReached) {
    try await unconfirmed.reveal(20, from: first)
  }
  #expect(submitted == 2)
  #expect(try await !(unconfirmed.move(.back)))
  await #expect(throws: Spaces.Navigator.Failure.permissionRequired) {
    try await Spaces.Navigator(snapshot: { current }, canPostSwipe: { false }, jump: { _, _ in
      Issue.record("Permission failure must not jump")
      return middle
    })
    .move(.adjacent(.next))
  }
  let cancelled = Spaces.Navigator(snapshot: { current }, jump: { _, _ in
    throw CancellationError()
  })
  await #expect(throws: CancellationError.self) {
    try await cancelled.move(.adjacent(.next))
  }
  #expect(try await !(cancelled.move(.back)))
  #expect(submitted == 2)
}

@Test func navigationSnapshotRejectsInvalidSpaceIDsAndConflictingAliases() {
  let invalidRows: [[String: Any]] = [
    ["id64": 0], ["id64": -1], ["id64": 2.5], ["id64": true],
    ["id64": 2, "ManagedSpaceID": 3],
  ]
  for invalidRow in invalidRows {
    #expect(Spaces.Snapshot(row: [
      "Display Identifier": "Main", "Current Space": ["id64": 10],
      "Spaces": [["id64": 10, "type": 0], invalidRow],
    ]) == nil)
  }
  #expect(Spaces.Snapshot(row: [
    "Display Identifier": "Main", "Current Space": ["id64": 10, "ManagedSpaceID": 20],
    "Spaces": [["id64": 10, "type": 0], ["id64": 20, "type": 0]],
  ]) == nil)
}

@Test func `navigation snapshot does not guess desktop numbers after an unknown type`() throws {
  let snapshot = try #require(Spaces.Snapshot(row: [
    "Display Identifier": "Main", "Current Space": ["id64": 10],
    "Spaces": [["id64": 10, "type": 0], ["id64": 20, "type": false], ["id64": 30, "type": 0]],
  ]))
  #expect(snapshot.route(toDesktop: 1)?.id == 10)
  #expect(snapshot.route(toDesktop: 2) == nil)
  #expect(snapshot.adjacent(to: .next) == 20)
  #expect(snapshot.distance(toSpace: 30) == 2)
}

@Test func dockSwipePayload() {
  for direction in [Spaces.Direction.next, .previous] {
    for naturalScrolling in [true, false] {
      let sign = direction.sign(naturalScrolling: naturalScrolling)
      #expect(sign == (direction == .next ? -1 : 1) * (naturalScrolling ? 1 : -1))
      for phase in Spaces.Phase.allCases {
        let ended = phase == .ended
        let record = Spaces.record(phase: phase, sign: sign, timestamp: 42)
        #expect(record.count == (ended ? 100 : 72))
        #expect(Array(record.prefix(4)) == [0, ended ? 96 : 68, 0x10, 0x6D])
        func read32(_ offset: Int) -> UInt32 {
          record[offset ..< offset + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) }
        }
        #expect(read32(4) == 42)
        #expect(read32(28) == (ended ? 2 : 1))
        #expect(read32(40) == phase.rawValue << 24)
        #expect(Int32(bitPattern: read32(68)) == Int32(sign * 6553))
        if ended { #expect(Int32(bitPattern: read32(88)) == Int32(sign * 9999 * 65536)) }
      }
    }
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27))
func dockSwipeRoundTripsThroughCoreGraphics() throws {
  for direction in [Spaces.Direction.next, .previous] {
    for travel in [Spaces.SwipeTravel.standard, .reduced, .minimal, .commit] {
      let pairs = try #require(Spaces.events(direction: direction, naturalScrolling: true, travel: travel))
      #expect(pairs.map(\.count) == [2, 2, 2])
      #expect(pairs.allSatisfy { $0.map(\.type.rawValue) == [30, 29] })
    }
  }
}

@Test func shorterSwipeTravelOnlyChangesTheProgressRecord() {
  let baseline = Spaces.record(phase: .ended, sign: -1, timestamp: 42)
  for (travel, fixedProgress) in [(Spaces.SwipeTravel.reduced, Int32(-3276)), (.minimal, -1966)] {
    let record = Spaces.record(phase: .ended, sign: -1, timestamp: 42, travel: travel)
    let progress = record[68 ..< 72].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    #expect(Int32(bitPattern: progress) == fixedProgress)
    #expect(record.prefix(68) == baseline.prefix(68))
    #expect(record.suffix(from: 72) == baseline.suffix(from: 72))
  }
}

@Test func commitTravelPreservesTheEntireTerminalRecord() {
  for sign in [-1.0, 1.0] {
    for phase in Spaces.Phase.allCases {
      let baseline = Spaces.record(phase: phase, sign: sign, timestamp: 42)
      let commit = Spaces.record(phase: phase, sign: sign, timestamp: 42, travel: .commit)
      if phase == .ended {
        #expect(commit == baseline)
      } else {
        let progress = commit[68 ..< 72].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        #expect(Int32(bitPattern: progress) == Int32(sign))
        #expect(commit.prefix(68) == baseline.prefix(68))
      }
    }
  }
}
