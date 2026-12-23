@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test func `reads and performs an advertised action within the session`() throws {
  try withGeometryFixture { fixture, session, window in
    fixture.advertisedActions = ["AXPress", "Name:Close\nTarget:0x0\nSelector:(null)"]
    let actions = try session.actionNames(on: window)
    #expect(actions == fixture.advertisedActions)
    try session.perform(.advertised(#require(actions.last)), on: window)
  }
}

@Test func `queries position and size settable without writing`() throws {
  try withGeometryFixture { fixture, session, window in
    fixture.settableAttributes = [kAXPositionAttribute: true, kAXSizeAttribute: false]
    let positionSettable = try session.isSettable(.position, of: window)
    let sizeSettable = try session.isSettable(.size, of: window)
    #expect(positionSettable)
    #expect(!sizeSettable)
    #expect(fixture.frameWrites.isEmpty)
  }
}

@Test(arguments: [AXS.Failure.Kind.attributeUnsupported, .cannotComplete])
private func `settable query preserves transport failure`(kind: AXS.Failure.Kind) throws {
  try withGeometryFixture { fixture, session, window in
    let status: AXError = kind == .attributeUnsupported ? .attributeUnsupported : .cannotComplete
    fixture.settableError = AXS.Failure(kind, operation: kAXPositionAttribute, rawAXStatus: status.rawValue)
    let failure = #expect(throws: AXS.Failure.self) {
      try session.isSettable(.position, of: window)
    }
    #expect(failure?.kind == kind)
    #expect(failure?.operation == kAXPositionAttribute)
    #expect(failure?.rawAXStatus == status.rawValue)
  }
}

@Test func `frame write reports observed clamping and orders position before size`() throws {
  try withGeometryFixture { fixture, session, window in
    let requested = CGRect(x: -400, y: -20, width: 65, height: 200)
    let observed = try session.setFrame(requested, of: window)
    #expect(observed == CGRect(x: -400, y: -20, width: 100, height: 200))
    #expect(fixture.frameWrites == [kAXPositionAttribute, kAXSizeAttribute])
  }
}

@Test(arguments: [AXS.FrameWriteFailure.Step.position, .size, .readback])
private func `frame write reports failed step without rollback`(step: AXS.FrameWriteFailure.Step) throws {
  try withGeometryFixture { fixture, session, window in
    fixture.failGeometry = step == .position ? kAXPositionAttribute : step == .size ? kAXSizeAttribute : nil
    fixture.geometryReadError = step == .readback
    let requested = CGRect(x: 20, y: 40, width: 300, height: 200)
    do {
      _ = try session.setFrame(requested, of: window)
      Issue.record("Expected frame write failure")
    } catch let failure as AXS.FrameWriteFailure {
      #expect(failure.step == step)
      let cause = try #require(failure.cause as? AXS.Failure)
      #expect(cause.kind == (step == .readback ? .noValue : .cannotComplete))
      #expect(cause.rawAXStatus == (step == .readback ? nil : -25204))
    }
    #expect(fixture.frameWrites == (step == .position ? [kAXPositionAttribute] : [
      kAXPositionAttribute,
      kAXSizeAttribute,
    ]))
    #expect(fixture.framePosition.x == (step == .position ? -140 : 20))
    #expect(fixture.frameSize.width == (step == .readback ? 300 : 30))
  }
}

@Test func `invalid geometry does not write any attribute`() throws {
  try withGeometryFixture { fixture, session, window in
    #expect(throws: AXS.Failure.self) {
      try session.setFrame(CGRect(x: 20, y: 40, width: -1, height: 200), of: window)
    }
    #expect(throws: AXS.Failure.self) {
      try session.write(.position, value: CGPoint(x: CGFloat.infinity, y: 0), to: window)
    }
    #expect(fixture.frameWrites.isEmpty)
  }
}

@Test func `window identity rejects substitution and foreign workers`() throws {
  try withGeometryFixture { fixture, session, window in
    #expect(throws: AXS.Failure.self) { try session.windowIdentity(session.application) }
    let identity = try session.windowIdentity(window)
    #expect(try session.matchesWindow(identity, window))
    fixture.sheets = [fixture.first]
    let other = try #require(try session.attachedSheets(of: window).first)
    #expect(try !session.matchesWindow(identity, other))
    try withGeometryFixture { _, another, candidate in
      let matched = try another.matchesWindow(identity, candidate)
      #expect(!matched)
    }
  }
}

@Test func `pinned window raise rechecks identity across transactions`() throws {
  let queue = DispatchQueue(label: "WindowIdentityFixture")
  try queue.sync {
    let fixture = Fixture()
    let initial = try AXS.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
    let identity = try initial.windowIdentity(#require(try initial.windows().first))
    initial.invalidate()
    let next = try AXS.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
    defer { next.invalidate() }
    let rows = try next.windows()
    let stale = try next.raiseWindow(identity, matching: { $0 == rows[1] }, isCurrent: { true })
    let duplicate = try next.raiseWindow(identity, matching: { _ in true }, isCurrent: { true })
    let lost = try next.raiseWindow(identity, matching: { $0 == rows[0] }, isCurrent: { false })
    #expect(!stale && !duplicate && !lost && fixture.raisedHandles.isEmpty)
    let raised = try next.raiseWindow(identity, matching: { $0 == rows[0] }, isCurrent: { true })
    #expect(raised && fixture.raisedHandles == [fixture.first])
  }
}

@Test func `window ID candidate is absent without A native handle`() throws {
  try withGeometryFixture { _, session, window in
    let id = try session.windowIDCandidate(for: window)
    #expect(id == nil)
  }
}

@Test func `application aliases and foreign AX windows never reach the ID bridge`() throws {
  try withGeometryFixture { fixture, session, window in
    fixture.focusedWindow = fixture.app
    #expect(throws: AXS.Failure.self) { try session.focusedWindow() }
    let other = try session.element(fixture.otherApp)
    fixture.owners[try session.handle(for: window)] = 43
    for (target, pid) in [(session.application, 42), (other, 43), (window, 42), (window, 0)] {
      let id = try session.verifiedWindowID(for: target, ownedBy: pid_t(pid), lookup: { _ in
        Issue.record("Unexpected bridge lookup")
        return 7
      }, rows: { _ in nil })
      #expect(id == nil)
    }
  }
}

@Test func `window ID requires one matching compositor row and a nonzero bridge result`() throws {
  try withGeometryFixture { _, session, window throws in
    let match: NSDictionary = [kCGWindowNumber: 7, kCGWindowOwnerPID: 42]
    func candidate(_ rows: [NSDictionary]?, id: CGWindowID? = 7) throws -> CGWindowID? {
      try session.verifiedWindowID(for: window, ownedBy: 42, lookup: { _ in id }, rows: { _ in rows })
    }
    #expect(try candidate([match]) == 7)
    #expect(try candidate([match], id: nil) == nil)
    #expect(try candidate([match], id: 0) == nil)
    #expect(try candidate(nil) == nil)
    #expect(try candidate([]) == nil)
    #expect(try candidate([match, match]) == nil)
    #expect(try candidate([[kCGWindowNumber: 7]]) == nil)
    #expect(try candidate([[kCGWindowNumber: 8, kCGWindowOwnerPID: 42]]) == nil)
    #expect(try candidate([[kCGWindowNumber: 7, kCGWindowOwnerPID: 43]]) == nil)
  }
}

@Test func `a direct window hit and an explicitly requested peer retain their own identities`() throws {
  try withGeometryFixture { fixture, session, _ in
    let hit = try AXS.Session(
      root: fixture.first, transport: fixture, timeout: 1, queue: session.queue, request: .init(),
    )
    defer { hit.invalidate() }
    fixture.owners[fixture.nested] = 43
    let peer = try #require(try session.windows(in: 43).first)
    for (scope, target, pid) in [(hit, hit.application, pid_t(42)), (session, peer, pid_t(43))] {
      let id = try scope.verifiedWindowID(for: target, ownedBy: pid, lookup: { _ in 7 }, rows: { id in
        [[kCGWindowNumber: id, kCGWindowOwnerPID: pid]]
      })
      #expect(id == 7)
    }
  }
}

@Test func `application menu bar supports typed enabled reads and pick`() async throws {
  let client = AXS.Client(makeTransport: { Fixture() })
  try await client.withApplication(processIdentifier: 42) { session in
    let menu = try #require(try session.menuBar())
    let item = try #require(try session.children(of: menu).first)
    #expect(try session.read(.enabled, of: item))
    try session.perform(.pick, on: item)
  }
}

@Test func `focused child search preserves order and does not descend`() async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.focusOnApp = true
    return fixture
  })
  try await client.withFocusedElement { group in
    let first = try group.firstChild {
      try $0.read(.focused) || $0.read(.selected)
    }
    let url = try first?.read(.url)
    #expect(url?.lastPathComponent == "first")
    let nested = try group.firstChild { try $0.read(.url).lastPathComponent == "nested" }
    #expect(nested == nil)
  }
}

@Test func `readable children search skips unreadable node and keeps preorder`() async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.focusOnApp = true
    fixture.secondHasReadableChildren = true
    return fixture
  })
  try await client.withFocusedElement { root in
    var visited: [String] = []
    let match = try root.firstInSubtreeWithReadableChildren { node in
      try visited.append(node.read(.role) == .webArea ? node.read(.url).lastPathComponent : "root")
      return try node.read(.focused)
    }
    #expect(visited == ["root", "first", "second"])
    #expect(try match?.read(.url).lastPathComponent == "second")
  }
}

@Test func `readable children search reports budget exhaustion`() async {
  let client = AXS.Client(makeTransport: { Fixture() })
  await #expect(throws: AXS.Failure.self) {
    try await client.withFocusedElement { root in
      try root.firstInSubtreeWithReadableChildren(budget: .init(maximumNodes: 1)) { _ in false } != nil
    }
  }
}

@Test func `leaf search reads only leaves in depth first order`() async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.focusOnApp = true
    fixture.nestedHasReadableChildren = true
    fixture.secondHasReadableChildren = true
    return fixture
  })
  try await client.withFocusedElement { root in
    var visited: [String] = []
    let match = try root.firstLeaf { leaf in
      let path = try leaf.read(.url).lastPathComponent
      visited.append(path)
      return path == "second"
    }
    #expect(visited == ["nested", "second"])
    #expect(try match?.read(.url).lastPathComponent == "second")
  }
}

@Test func `leaf search does not treat unreadable children as A leaf`() async {
  let client = AXS.Client(makeTransport: { Fixture() })
  await #expect(throws: AXS.Failure.self) {
    try await client.withFocusedElement { root in
      try root.firstLeaf { _ in
        Issue.record("Unreadable children must not count as a leaf")
        return true
      } != nil
    }
  }
}

@Test func `selected direct child search stops at first match`() async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.focusOnApp = true
    fixture.selectBothDirectChildren = true
    return fixture
  })
  try await client.withFocusedElement { container in
    var inspected: [String] = []
    let child = try container.firstChild {
      try inspected.append($0.read(.url).lastPathComponent)
      return try $0.read(.selected)
    }
    #expect(try child?.read(.url).lastPathComponent == "first")
    #expect(inspected == ["first"])
  }
}

@Test func `press uses scoped element handle`() throws {
  let queue = DispatchQueue(label: "AccessibilitySystemTests.press")
  try queue.sync {
    let fixture = Fixture()
    let session = try AXS.Session(
      pid: 42,
      transport: fixture,
      timeout: 0.25,
      queue: queue,
      request: AXS.Request(),
    )
    defer { session.invalidate() }
    let target = try session.focusedElement()
    try session.perform(.press, on: target)
    #expect(fixture.pressedHandles == [fixture.first])
  }
}

@Test func `focused element can read empty selection and write replacement`() async throws {
  let client = AXS.Client(makeTransport: { Fixture() })
  try await client.withFocusedElement { focused in
    #expect(try focused.read(.selectedText).isEmpty)
    try focused.write(.selectedText, value: "replacement")
    #expect(try focused.read(.selectedText) == "replacement")
  }
}

@Test func `focus and window relations share one session`() async throws {
  let client = AXS.Client(makeTransport: { Fixture() })
  try await client.withApplication(processIdentifier: 42) { session in
    let focus = try session.focusedElement()
    let window = try #require(try session.focusedWindow())
    #expect(try session.parent(of: focus) == window)
    #expect(try session.parent(of: window) == nil)
  }
}

@Test func `hit test uses global coordinates and reads hit element`() async throws {
  let point = CGPoint(x: -120.5, y: 44.25)
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.hitPoint = point
    return fixture
  })

  let (role, frame) = try await client.withElement(at: point) { try ($0.read(.role), $0.frame()) }
  #expect(role == .webArea)
  #expect(frame == CGRect(x: -140, y: 40, width: 30, height: 10))
  #expect(frame.contains(point))
}

@Test func `session hit shares identity with traversed element`() async throws {
  let point = CGPoint(x: -120.5, y: 44.25)
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.hitPoint = point
    fixture.hitHasWindow = true
    return fixture
  })
  try await client.withApplication(processIdentifier: 42) { session in
    let children = try session.children(of: session.application)
    let hit = try session.element(at: point)
    #expect(hit == children[0])
    #expect(hit != children[1])
    #expect(try session.window(containing: hit) == children[1])
    #expect(try session.read(.role, of: hit) == .webArea)
    #expect(throws: AXS.Failure.self) { try session.element(at: .zero) }
  }
}

@Test(arguments: [false, true])
func `directional window hit resolves A window or its relationship`(direct: Bool) async throws {
  let point = CGPoint(x: -120.5, y: 44.25)
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.hitPoint = point
    fixture.hitIsWindow = direct
    fixture.hitHasWindow = !direct
    return fixture
  })
  try await client.withApplication(processIdentifier: 42) { session in
    let windows = try session.windows()
    let hit = try session.window(at: point)
    #expect(hit == windows[direct ? 0 : 1])
    let other = try session.windows(in: 43)
    #expect(other.count == 1)
    #expect(other.allSatisfy { !windows.contains($0) })
  }
}

@Test func `directional window hit does not guess when the relationship is missing`() async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.hitPoint = .zero
    return fixture
  })
  try await client.withApplication(processIdentifier: 42) { session in
    let hit = try session.window(at: .zero)
    #expect(hit == nil)
  }
}

@Test func `bounded window enumeration rejects overflow`() async throws {
  let client = AXS.Client(makeTransport: { Fixture() })
  try await client.withApplication(processIdentifier: 42) { session in
    do {
      _ = try session.windows(limit: 1)
      Issue.record("Expected a window enumeration limit failure")
    } catch let error as AXS.Failure {
      #expect(error.kind == .traversalLimitReached)
      #expect(error.operation == kAXWindowsAttribute)
    }
    #expect(try session.windows(limit: 2) == session.windows())
  }
}
