@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

private typealias AX = AccessibilitySystem // swiftlint:disable:this type_name

// A fresh fixture is constructed on the worker for every transaction.
private final class Fixture: AX.Transport {
  var frameWrites: [String] = []
  var failGeometry: String?
  var framePosition = CGPoint(x: -140, y: 40)
  var frameSize = CGSize(width: 30, height: 10)
  var geometryReadError = false
  var settableAttributes: [String: Bool] = [:]
  var settableError: AX.Failure?
  let app = AX.Handle()
  let otherApp = AX.Handle()
  let first = AX.Handle()
  let second = AX.Handle()
  let nested = AX.Handle()
  var timeoutHandles: Set<AX.Handle> = []
  var failWindows = false
  var failTimeout = false
  var failRaise = false
  var raisedHandles: [AX.Handle] = []
  var pressedHandles: [AX.Handle] = []
  var advertisedActions: [String] = []
  var mainHandle: AX.Handle?
  var selectedText = ""
  var selectedRange = NSRange(location: 0, length: 0)
  var missingSelection = false
  var missingFirstURL = false
  var selectedFiles: [AX.Handle]?
  var stringURL = false
  var cycle = false
  var malformedRole = false
  var onRead: (() -> Void)?
  var hitPoint: CGPoint?
  var hitIsWindow = false
  var hitHasWindow = false
  var textField: AX.Handle?
  var secureField = false
  var selectBothDirectChildren = false
  var secondHasReadableChildren = false
  var nestedHasReadableChildren = false

  func application(_ pid: Int32) -> AX.Handle { pid == 43 ? otherApp : app }
  var focusOnApp = false
  func focusedElement() throws -> AX.Handle { focusOnApp ? app : first }
  func element(at point: CGPoint) throws -> AX.Handle {
    guard point == hitPoint else {
      throw AX.Failure(.noValue, operation: "elementAtPosition", rawAXStatus: AXError.noValue.rawValue)
    }

    return first
  }

  func setTimeout(_ seconds: Float, on handle: AX.Handle) throws {
    #expect(seconds > 0)
    if failTimeout {
      throw AX.Failure(
        .cannotComplete,
        operation: "setMessagingTimeout",
        rawAXStatus: -25204,
      )
    }
    timeoutHandles.insert(handle)
  }

  func read(_ name: String, from handle: AX.Handle) throws -> AX.ReadValue {
    onRead?()
    #expect(timeoutHandles.contains(handle))
    if name == "AXFocused" { return .bool(handle == second) }
    if name == "AXSelected" {
      return .bool(handle == first || handle == nested || (selectBothDirectChildren && handle == second))
    }
    if name == "AXFocusedWindow", handle == app { return .element(second) }
    if let textField {
      if name == kAXFocusedUIElementAttribute, handle == app { return .element(textField) }
      if handle == textField {
        if name == kAXWindowAttribute { return .element(second) }
        if name == kAXRoleAttribute { return .string(kAXTextFieldRole) }
        if name == kAXEnabledAttribute { return .bool(true) }
        if name == kAXSubroleAttribute, secureField { return .string(kAXSecureTextFieldSubrole) }
      }
    }
    if name == kAXFocusedUIElementAttribute, handle == app, selectedFiles != nil { return .element(first) }
    if name == kAXSelectedRowsAttribute, handle == first, let selectedFiles { return .elements(selectedFiles) }
    if name == kAXURLAttribute, handle == nested, selectedFiles != nil { return .url(URL(fileURLWithPath: "/tmp/a file.png")) }
    if name == kAXWindowAttribute, handle == first, hitHasWindow { return .element(second) }
    if name == kAXMenuBarAttribute, handle == app { return .element(first) }
    if name == kAXEnabledAttribute { return .bool(handle == nested) }
    if name == "AXParent", handle == first { return .element(second) }
    if name == "AXPosition" {
      if geometryReadError { throw AX.Failure(.noValue, operation: name) }
      return .point(framePosition)
    }
    if name == kAXSelectedTextRangeAttribute { return .range(selectedRange) }
    if name == "AXSize" { return .size(frameSize) }
    if name == "AXSelectedText" {
      #expect(handle == first)
      if missingSelection { throw AX.Failure(.noValue, operation: name) }
      return .string(selectedText)
    }
    if name == "AXWindows" {
      if failWindows {
        throw AX.Failure(.cannotComplete, operation: name, rawAXStatus: -25204)
      }
      return .elements(handle == otherApp ? [nested] : [first, second])
    }

    if name == "AXChildren" {
      if handle == app { return .elements([first, second]) }
      if handle == first { return .elements([nested]) }
      if handle == second, secondHasReadableChildren { return .elements([]) }
      if handle == nested, nestedHasReadableChildren { return .elements([]) }
      if cycle { return .elements([app]) }
      throw AX.Failure(.attributeUnsupported, operation: name)
    }

    if name == "AXRole" {
      if malformedRole { return .malformed }
      if handle == first, hitIsWindow { return .string(kAXWindowRole) }
      return .string(handle == app ? "AXApplication" : "AXWebArea")
    }

    if name == "AXURL" {
      if handle == first && missingFirstURL { throw AX.Failure(.noValue, operation: name) }
      if stringURL { return .string("https://example.com") }
      let path = handle == first ? "first" : handle == second ? "second" : "nested"
      return .url(URL(string: "https://example.com/\(path)")!)
    }

    throw AX.Failure(.attributeUnsupported, operation: name)
  }

  func isSettable(_ name: String, on handle: AX.Handle) throws -> Bool {
    #expect(timeoutHandles.contains(handle))
    #expect(handle == second)
    if let settableError { throw settableError }
    guard let settable = settableAttributes[name] else {
      throw AX.Failure(.attributeUnsupported, operation: name)
    }

    return settable
  }

  func bounds(for range: NSRange, from handle: AX.Handle) throws -> CGRect {
    #expect(timeoutHandles.contains(handle))
    #expect(handle == first)
    #expect(range == selectedRange)
    return CGRect(x: -140, y: 40, width: range.length * 8, height: 10)
  }

  func actionNames(on handle: AX.Handle) throws -> [String] {
    #expect(timeoutHandles.contains(handle))
    return advertisedActions
  }

  func perform(_ action: AX.Action, on handle: AX.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    switch action {
    case .raise:
      if failRaise {
        throw AX.Failure(.actionUnsupported, operation: kAXRaiseAction,
                         rawAXStatus: AXError.actionUnsupported.rawValue)
      }
      raisedHandles.append(handle)
    case .press:
      pressedHandles.append(handle)
    case .pick:
      #expect(handle == nested)
    case .advertised(let name):
      #expect(advertisedActions.contains(name))
    }
  }

  func write(_ name: String, value: Bool, to handle: AX.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    #expect(name == "AXMain")
    mainHandle = value ? handle : nil
  }

  func write(_ name: String, value: String, to handle: AX.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    #expect(handle == first)
    #expect(name == "AXSelectedText")
    selectedText = value
  }

  func write(_ name: String, value: CGPoint, to handle: AX.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    #expect(name == kAXPositionAttribute)
    frameWrites.append(name)
    if failGeometry == name { throw AX.Failure(.cannotComplete, operation: name, rawAXStatus: -25204) }
    framePosition = value
  }

  func write(_ name: String, value: CGSize, to handle: AX.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    #expect(name == kAXSizeAttribute)
    frameWrites.append(name)
    if failGeometry == name { throw AX.Failure(.cannotComplete, operation: name, rawAXStatus: -25204) }
    frameSize = CGSize(width: max(100, value.width), height: value.height)
  }
}

@Test func readsAndPerformsAnAdvertisedActionWithinTheSession() throws {
  try withGeometryFixture { fixture, session, window in
    fixture.advertisedActions = ["AXPress", "Name:Close\nTarget:0x0\nSelector:(null)"]
    let actions = try session.actionNames(on: window)
    #expect(actions == fixture.advertisedActions)
    try session.perform(.advertised(try #require(actions.last)), on: window)
  }
}

@Test func queriesPositionAndSizeSettableWithoutWriting() throws {
  try withGeometryFixture { fixture, session, window in
    fixture.settableAttributes = [kAXPositionAttribute: true, kAXSizeAttribute: false]
    let positionSettable = try session.isSettable(.position, of: window)
    let sizeSettable = try session.isSettable(.size, of: window)
    #expect(positionSettable)
    #expect(!sizeSettable)
    #expect(fixture.frameWrites.isEmpty)
  }
}

@Test(arguments: [AX.Failure.Kind.attributeUnsupported, .cannotComplete])
private func settableQueryPreservesTransportFailure(kind: AX.Failure.Kind) throws {
  try withGeometryFixture { fixture, session, window in
    let status: AXError = kind == .attributeUnsupported ? .attributeUnsupported : .cannotComplete
    fixture.settableError = AX.Failure(kind, operation: kAXPositionAttribute, rawAXStatus: status.rawValue)
    let failure = #expect(throws: AX.Failure.self) {
      try session.isSettable(.position, of: window)
    }
    #expect(failure?.kind == kind)
    #expect(failure?.operation == kAXPositionAttribute)
    #expect(failure?.rawAXStatus == status.rawValue)
  }
}

@Test func frameWriteReportsObservedClampingAndOrdersPositionBeforeSize() throws {
  try withGeometryFixture { fixture, session, window in
    let requested = CGRect(x: -400, y: -20, width: 65, height: 200)
    let observed = try session.setFrame(requested, of: window)
    #expect(observed == CGRect(x: -400, y: -20, width: 100, height: 200))
    #expect(fixture.frameWrites == [kAXPositionAttribute, kAXSizeAttribute])
  }
}

@Test(arguments: [AX.FrameWriteFailure.Step.position, .size, .readback])
private func frameWriteReportsFailedStepWithoutRollback(step: AX.FrameWriteFailure.Step) throws {
  try withGeometryFixture { fixture, session, window in
    fixture.failGeometry = step == .position ? kAXPositionAttribute : step == .size ? kAXSizeAttribute : nil
    fixture.geometryReadError = step == .readback
    let requested = CGRect(x: 20, y: 40, width: 300, height: 200)
    do {
      _ = try session.setFrame(requested, of: window)
      Issue.record("Expected frame write failure")
    } catch let failure as AX.FrameWriteFailure {
      #expect(failure.step == step)
      let cause = try #require(failure.cause as? AX.Failure)
      #expect(cause.kind == (step == .readback ? .noValue : .cannotComplete))
      #expect(cause.rawAXStatus == (step == .readback ? nil : -25204))
    }
    #expect(fixture.frameWrites == (step == .position ? [kAXPositionAttribute] : [kAXPositionAttribute, kAXSizeAttribute]))
    #expect(fixture.framePosition.x == (step == .position ? -140 : 20))
    #expect(fixture.frameSize.width == (step == .readback ? 300 : 30))
  }
}

@Test func invalidGeometryDoesNotWriteAnyAttribute() throws {
  try withGeometryFixture { fixture, session, window in
    #expect(throws: AX.Failure.self) {
      try session.setFrame(CGRect(x: 20, y: 40, width: -1, height: 200), of: window)
    }
    #expect(throws: AX.Failure.self) {
      try session.write(.position, value: CGPoint(x: CGFloat.infinity, y: 0), to: window)
    }
    #expect(fixture.frameWrites.isEmpty)
  }
}

private func withGeometryFixture(_ test: (Fixture, AX.Session, AX.Element) throws -> Void) throws {
  let queue = DispatchQueue(label: "GeometryFixture")
  try queue.sync {
    let fixture = Fixture()
    let session = try AX.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
    defer { session.invalidate() }
    let window = try #require(try session.focusedWindow())
    try test(fixture, session, window)
  }
}

@Test func textFocusRejectsAnotherFieldInTheSameWindowAndSecureInput() throws {
  try withGeometryFixture { fixture, session, window in
    fixture.textField = fixture.first
    let focus = try #require(try session.textFocus(in: window))
    #expect(try session.matchesTextFocus(focus, in: window))
    fixture.textField = fixture.nested
    #expect(try !session.matchesTextFocus(focus, in: window))
    fixture.textField = fixture.first
    fixture.secureField = true
    #expect(try session.textFocus(in: window) == nil)
    #expect(try !session.matchesTextFocus(focus, in: window))
  }
}

@Test func windowIDCandidateIsAbsentWithoutANativeHandle() throws {
  try withGeometryFixture { _, session, window in
    let id = try session.windowIDCandidate(for: window)
    #expect(id == nil)
  }
}

@Test func applicationMenuBarSupportsTypedEnabledReadsAndPick() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  try await client.withApplication(processIdentifier: 42) { session in
    let menu = try #require(try session.menuBar())
    let item = try #require(try session.children(of: menu).first)
    #expect(try session.read(.enabled, of: item))
    try session.perform(.pick, on: item)
  }
}

@Test func focusedChildSearchPreservesOrderAndDoesNotDescend() async throws {
  let client = AX.Client(makeTransport: {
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

@Test func readableChildrenSearchSkipsUnreadableNodeAndKeepsPreorder() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.focusOnApp = true
    fixture.secondHasReadableChildren = true
    return fixture
  })
  try await client.withFocusedElement { root in
    var visited: [String] = []
    let match = try root.firstInSubtreeWithReadableChildren { node in
      visited.append(try node.read(.role) == .webArea ? node.read(.url).lastPathComponent : "root")
      return try node.read(.focused)
    }
    #expect(visited == ["root", "first", "second"])
    #expect(try match?.read(.url).lastPathComponent == "second")
  }
}

@Test func readableChildrenSearchReportsBudgetExhaustion() async {
  let client = AX.Client(makeTransport: { Fixture() })
  await #expect(throws: AX.Failure.self) {
    try await client.withFocusedElement { root in
      try root.firstInSubtreeWithReadableChildren(budget: .init(maximumNodes: 1)) { _ in false } != nil
    }
  }
}

@Test func leafSearchReadsOnlyLeavesInDepthFirstOrder() async throws {
  let client = AX.Client(makeTransport: {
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

@Test func leafSearchDoesNotTreatUnreadableChildrenAsALeaf() async {
  let client = AX.Client(makeTransport: { Fixture() })
  await #expect(throws: AX.Failure.self) {
    try await client.withFocusedElement { root in
      try root.firstLeaf { _ in
        Issue.record("Unreadable children must not count as a leaf")
        return true
      } != nil
    }
  }
}

@Test func selectedDirectChildSearchStopsAtFirstMatch() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.focusOnApp = true
    fixture.selectBothDirectChildren = true
    return fixture
  })
  try await client.withFocusedElement { container in
    var inspected: [String] = []
    let child = try container.firstChild {
      inspected.append(try $0.read(.url).lastPathComponent)
      return try $0.read(.selected)
    }
    #expect(try child?.read(.url).lastPathComponent == "first")
    #expect(inspected == ["first"])
  }
}

@Test func pressUsesScopedElementHandle() throws {
  let queue = DispatchQueue(label: "AccessibilitySystemTests.press")
  try queue.sync {
    let fixture = Fixture()
    let session = try AX.Session(pid: 42, transport: fixture, timeout: 0.25,
                                 queue: queue, request: AX.Request())
    defer { session.invalidate() }
    let target = try session.focusedElement()
    try session.perform(.press, on: target)
    #expect(fixture.pressedHandles == [fixture.first])
  }
}

@Test func focusedElementCanReadEmptySelectionAndWriteReplacement() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  try await client.withFocusedElement { focused in
    #expect(try focused.read(.selectedText).isEmpty)
    try focused.write(.selectedText, value: "replacement")
    #expect(try focused.read(.selectedText) == "replacement")
  }
}

@Test func focusAndWindowRelationsShareOneSession() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  try await client.withApplication(processIdentifier: 42) { session in
    let focus = try session.focusedElement()
    let window = try #require(try session.focusedWindow())
    #expect(try session.parent(of: focus) == window)
    #expect(try session.parent(of: window) == nil)
  }
}

@Test func hitTestUsesGlobalCoordinatesAndReadsHitElement() async throws {
  let point = CGPoint(x: -120.5, y: 44.25)
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.hitPoint = point
    return fixture
  })

  let (role, frame) = try await client.withElement(at: point) { (try $0.read(.role), try $0.frame()) }
  #expect(role == .webArea)
  #expect(frame == CGRect(x: -140, y: 40, width: 30, height: 10))
  #expect(frame.contains(point))
}

@Test func `session hit shares identity with traversed element`() async throws {
  let point = CGPoint(x: -120.5, y: 44.25)
  let client = AX.Client(makeTransport: {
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
    #expect(throws: AX.Failure.self) { try session.element(at: .zero) }
  }
}

@Test(arguments: [false, true])
func directionalWindowHitResolvesAWindowOrItsRelationship(direct: Bool) async throws {
  let point = CGPoint(x: -120.5, y: 44.25)
  let client = AX.Client(makeTransport: {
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

@Test func directionalWindowHitDoesNotGuessWhenTheRelationshipIsMissing() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.hitPoint = .zero
    return fixture
  })
  try await client.withApplication(processIdentifier: 42) { session in
    let hit = try session.window(at: .zero)
    #expect(hit == nil)
  }
}

@Test func boundedWindowEnumerationRejectsOverflow() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  try await client.withApplication(processIdentifier: 42) { session in
    do {
      _ = try session.windows(limit: 1)
      Issue.record("Expected a window enumeration limit failure")
    } catch let error as AX.Failure {
      #expect(error.kind == .traversalLimitReached)
      #expect(error.operation == kAXWindowsAttribute)
    }
    #expect(try session.windows(limit: 2) == session.windows())
  }
}

@Test func nativeDecoderValidatesGeometryWithoutRemoteCalls() throws {
  var position = CGPoint(x: -140, y: 40)
  var size = CGSize(width: 30, height: 10)
  var range = CFRange(location: 0, length: 1)

  let axPosition = try #require(AXValueCreate(.cgPoint, &position))
  let axSize = try #require(AXValueCreate(.cgSize, &size))
  let axRange = try #require(AXValueCreate(.cfRange, &range))
  let positionAttribute = AX.Attribute<CGPoint>.position
  let sizeAttribute = AX.Attribute<CGSize>.size
  let decodedPosition = try AX.NativeTransport.decode(axPosition, operation: "AXPosition")
  #expect(try positionAttribute.decode(decodedPosition) == position)
  #expect(try sizeAttribute.decode(AX.NativeTransport.decode(axSize, operation: "AXSize")) == size)
  #expect(throws: AX.Failure.self) { try sizeAttribute.decode(decodedPosition) }
  let rangeValue = try AX.NativeTransport.decode(axRange, operation: kAXSelectedTextRangeAttribute)
  #expect(try AX.Attribute<NSRange>.selectedTextRange.decode(rangeValue) == NSRange(location: 0, length: 1))
  #expect(throws: AX.Failure.self) { try positionAttribute.decode(rangeValue) }
}

@Test(arguments: [0, 3])
func focusedElementRequestsBoundsForCaretOrSelection(_ length: Int) async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.selectedRange = NSRange(location: 4, length: length)
    return fixture
  })
  let bounds = try await client.withFocusedElement { focused in
    try focused.bounds(for: focused.read(.selectedTextRange))
  }
  #expect(bounds == CGRect(x: -140, y: 40, width: length * 8, height: 10))
}

@Test func nativeDecoderValidatesRangeAndBoundsPayloads() throws {
  let operation = kAXBoundsForRangeParameterizedAttribute
  var rect = CGRect(x: -200, y: -10, width: 0, height: 16)
  let value = try #require(AXValueCreate(.cgRect, &rect))
  guard case .rect(let bounds) = try AX.NativeTransport.decode(value, operation: operation) else {
    Issue.record("Expected typed bounds")
    return
  }

  #expect(bounds == rect)

  rect = CGRect(x: -1, y: -1, width: -1, height: -1)
  let sentinel = try #require(AXValueCreate(.cgRect, &rect))
  #expect(throws: AX.Failure.self) { try AX.NativeTransport.decode(sentinel, operation: operation) }
  var malformedRange = CFRange(location: -1, length: 0)
  let range = try #require(AXValueCreate(.cfRange, &malformedRange))
  #expect(throws: AX.Failure.self) { try AX.NativeTransport.decode(range, operation: kAXSelectedTextRangeAttribute) }
}

@Test func hitTestPreservesNoValueAndDoesNotCallOperation() async {
  let client = AX.Client(makeTransport: { Fixture() })
  do {
    try await client.withElement(at: .zero) { _ in Issue.record("Unexpected hit") }
    Issue.record("Expected hit-test failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .noValue)
    #expect(failure.operation == "elementAtPosition")
    #expect(failure.rawAXStatus == AXError.noValue.rawValue)
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
}

@Test func nativeHitTestRejectsInvalidCoordinatesBeforeAXCall() {
  #expect(throws: AX.Failure.self) {
    try AX.NativeTransport().element(at: CGPoint(x: CGFloat.infinity, y: 0))
  }
}

@Test func missingSelectionIsNotAnEmptySelection() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.missingSelection = true
    return fixture
  })
  do {
    _ = try await client.withFocusedElement { try $0.read(.selectedText) }
    Issue.record("Expected no selected text value")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .noValue)
    #expect(failure.operation == "AXSelectedText")
  }
}

@Test func orderedWindowsAndTypedReads() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  let urls = try await client.withApplication(processIdentifier: 42) { session in
    try session.windows().map { try session.read(.url, of: $0).absoluteString }
  }
  #expect(urls == ["https://example.com/first", "https://example.com/second"])
}

@Test func typedURLReadRejectsString() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.stringURL = true
    return fixture
  })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      try session.read(.url, of: session.application)
    }
    Issue.record("Expected URL read to reject a string")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .malformedValue)
    #expect(failure.operation == "AXURL")
  }
}

@Test(arguments: [0, 1, 2])
func `focused selection requires one file in the focused window`(count: Int) async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.hitHasWindow = true
    fixture.selectedFiles = Array([fixture.nested, fixture.second].prefix(count))
    return fixture
  })
  let path = try await client.withApplication(processIdentifier: 42) { session in
    let window = try #require(try session.focusedWindow())
    return try? session.selectedFileURL(in: window)?.path
  }
  #expect(path == (count == 1 ? "/tmp/a file.png" : nil))
}

@Test func rootInclusionAndPreorder() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  let values = try await client.withApplication(processIdentifier: 42) { session in
    let root = try session.windows()[0]
    let included = try session.firstValue(of: .url, atRole: .webArea, under: root,
                                          includingRoot: true, missingValue: .skipNoValueOrUnsupported)
    let excluded = try session.firstValue(of: .url, atRole: .webArea, under: root,
                                          includingRoot: false, missingValue: .skipNoValueOrUnsupported)
    return [included?.lastPathComponent, excluded?.lastPathComponent]
  }
  #expect(values == ["first", "nested"])
}

@Test func missingValuePrunesMatchedRoleButNotSiblings() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.missingFirstURL = true
    return fixture
  })
  let result = try await client.withApplication(processIdentifier: 42) { session in
    try session.firstValue(of: .url, atRole: .webArea, under: session.application,
                           includingRoot: true, missingValue: .skipNoValueOrUnsupported)
  }
  #expect(result?.lastPathComponent == "second")
}

@Test func failedEnumerationPreservesStatus() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.failWindows = true
    return fixture
  })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { try $0.windows().count }
    Issue.record("Expected enumeration failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .cannotComplete)
    #expect(failure.rawAXStatus == -25204)
  }
}

@Test func raiseUsesWindowHandleAndChecksCancellationBeforeDispatch() throws {
  let queue = DispatchQueue(label: "AccessibilitySystemTests.raise")
  try queue.sync {
    let fixture = Fixture()
    let request = AX.Request()
    let session = try AX.Session(pid: 42, transport: fixture, timeout: 0.25,
                                 queue: queue, request: request)
    defer { session.invalidate() }
    let window = try #require(session.windows().first)

    try session.write(.main, value: true, to: window)
    #expect(fixture.mainHandle == fixture.first)
    try session.perform(.raise, on: window)
    #expect(fixture.raisedHandles == [fixture.first])

    request.cancel()
    #expect(throws: CancellationError.self) { try session.write(.main, value: false, to: window) }
    #expect(fixture.mainHandle == fixture.first)
    #expect(throws: CancellationError.self) { try session.perform(.raise, on: window) }
    #expect(fixture.raisedHandles == [fixture.first])
  }
}

@Test func failedRaisePreservesStatus() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.failRaise = true
    return fixture
  })
  do {
    try await client.withApplication(processIdentifier: 42) { session in
      let window = try #require(session.windows().first)
      try session.perform(.raise, on: window)
    }
    Issue.record("Expected raise failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .actionUnsupported)
    #expect(failure.operation == kAXRaiseAction)
    #expect(failure.rawAXStatus == AXError.actionUnsupported.rawValue)
  }
}

@Test func timeoutSetupFailureIsNotIgnored() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.failTimeout = true
    return fixture
  })
  await #expect(throws: AX.Failure.self) {
    try await client.withApplication(processIdentifier: 42) { _ in true }
  }
}

@Test func malformedValuesAreNotMissing() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.malformedRole = true
    return fixture
  })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      try session.firstValue(of: .url, atRole: .webArea, under: session.application,
                             includingRoot: true, missingValue: .skipNoValueOrUnsupported)
    }
    Issue.record("Expected malformed value failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .malformedValue)
  }
}

@Test func cyclesTerminateAndNoMatchIsNil() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.cycle = true
    return fixture
  })
  let result = try await client.withApplication(processIdentifier: 42) { session in
    try session.firstValue(of: .url, atRole: .button, under: session.application,
                           includingRoot: true, missingValue: .skipNoValueOrUnsupported)
  }
  #expect(result == nil)
}

@Test func budgetExhaustionIsNotNoMatch() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      try session.firstValue(of: .url, atRole: .button, under: session.application,
                             includingRoot: true, missingValue: .skipNoValueOrUnsupported,
                             budget: .init(maximumNodes: 1))
    }
    Issue.record("Expected budget failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .traversalLimitReached)
  }
}

@Test func traversalBudgetsDoNotSetTimeoutsOnUnvisitedChildren() throws {
  let queue = DispatchQueue(label: "AccessibilitySystemTests.traversal")
  try queue.sync {
    let fixture = Fixture()
    let session = try AX.Session(pid: 42, transport: fixture, timeout: 0.25,
                                 queue: queue, request: AX.Request())
    defer { session.invalidate() }

    for budget in [AX.TraversalBudget(maximumNodes: 1), .init(maximumDepth: 0)] {
      #expect(throws: AX.Failure.self) {
        try session.firstValue(of: .url, atRole: .webArea, under: session.application,
                               includingRoot: true, missingValue: .skipNoValueOrUnsupported,
                               budget: budget)
      }
      #expect(fixture.timeoutHandles == [fixture.app])
    }
    let match = try session.firstValue(of: .url, atRole: .webArea, under: session.application,
                                       includingRoot: true, missingValue: .skipNoValueOrUnsupported,
                                       budget: .init(maximumNodes: 2))
    #expect(match?.lastPathComponent == "first")
    #expect(fixture.timeoutHandles == [fixture.app, fixture.first])
  }
}

@Test func elementSearchPrunesSubtreesAndPreservesSiblingOrder() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  let path = try await client.withApplication(processIdentifier: 42) { session in
    var visited: [String] = []
    let result = try session.firstElement(under: session.application, includingRoot: false,
                                          missingChildren: .skipNoValueOrUnsupported) { element in
      let path = try session.read(.url, of: element).lastPathComponent
      visited.append(path)
      return path == "first" ? .prune : .match
    }
    #expect(visited == ["first", "second"])
    return try result.map { try session.read(.url, of: $0).lastPathComponent }
  }
  #expect(path == "second")
}

@Test func elementSearchBudgetStopsBeforeCallingVisitorForAnotherNode() async {
  let client = AX.Client(makeTransport: { Fixture() })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      let result = try session.firstElement(under: session.application, includingRoot: false,
                                            missingChildren: .skipNoValueOrUnsupported,
                                            budget: .init(maximumNodes: 1)) { _ in
        Issue.record("Visitor called beyond node budget")
        return .match
      }
      return result != nil
    }
    Issue.record("Expected traversal limit failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .traversalLimitReached)
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
}

@Test func invalidTimeoutIsRejected() async throws {
  let client = AX.Client(configuration: .init(messagingTimeout: .zero), makeTransport: { Fixture() })
  await #expect(throws: AX.Failure.self) {
    try await client.withApplication(processIdentifier: 42) { _ in true }
  }
}

@Test func cancellationBeforeDispatch() async throws {
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await AX.Client(makeTransport: { Fixture() })
      .withApplication(processIdentifier: 42) { _ in true }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func cancellationDuringReadIsObservedAfterIPC() async throws {
  let (started, continuation) = AsyncStream<Void>.makeStream()
  let release = DispatchSemaphore(value: 0)
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.onRead = {
      continuation.yield(())
      release.wait()
    }
    return fixture
  })
  let task = Task {
    try await client.withApplication(processIdentifier: 42) { try $0.windows().count }
  }
  var iterator = started.makeAsyncIterator()
  _ = await iterator.next()
  task.cancel()
  release.signal()
  await #expect(throws: CancellationError.self) { try await task.value }
  continuation.finish()
}

@Test func strictMissingPolicyThrows() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.missingFirstURL = true
    return fixture
  })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      try session.firstValue(of: .url, atRole: .webArea, under: session.application,
                             includingRoot: true, missingValue: .fail)
    }
    Issue.record("Expected missing-value failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .noValue)
  }
}

@Test func expiredAndForeignElementsAreRejected() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  try await client.withApplication(processIdentifier: 42) { session in
    let foreign = AX.Element(key: UUID(), scope: UUID())
    #expect(throws: AX.Failure.self) { try session.read(.role, of: foreign) }
    session.invalidate()
    #expect(throws: AX.Failure.self) { try session.windows() }
  }
}

@Test func depthAndElapsedBudgetsThrow() async throws {
  for budget in [AX.TraversalBudget(maximumDepth: 0),
                 AX.TraversalBudget(elapsedLimit: .init(secondsComponent: 0, attosecondsComponent: 1))] {
    let client = AX.Client(makeTransport: { Fixture() })
    do {
      _ = try await client.withApplication(processIdentifier: 42) { session in
        try session.firstValue(of: .url, atRole: .button, under: session.application,
                               includingRoot: true, missingValue: .skipNoValueOrUnsupported,
                               budget: budget)
      }
      Issue.record("Expected budget exhaustion")
    } catch let failure as AX.Failure {
      #expect(failure.kind == .traversalLimitReached)
    }
  }
}

@Test func roleDecoderPreservesAnUnrecognizedRole() throws {
  let role = try AX.Attribute<AX.Role>.role.decode(.string("AXExampleCustomRole"))
  #expect(role.rawValue == "AXExampleCustomRole")
}

@Test func nativeDecoderValidatesCFTypesWithoutRemoteCalls() throws {
  let decode = AX.NativeTransport.decode
  if case .string(let value) = try decode("AXWebArea" as CFString, "AXRole") {
    #expect(value == "AXWebArea")
  } else { Issue.record("Expected string") }
  let url = URL(string: "https://example.com")!
  if case .url(let value) = try decode(url as CFURL, "AXURL") {
    #expect(value == url)
  } else { Issue.record("Expected URL") }
  let element = AXUIElementCreateApplication(getpid())
  if case .elements(let values) = try decode([element] as CFArray, "AXChildren") {
    #expect(values.count == 1)
    #expect(values[0].native.map { CFEqual($0, element) } == true)
  } else { Issue.record("Expected elements") }
  if case .elements(let values) = try decode([] as CFArray, "AXChildren") {
    #expect(values.isEmpty)
  } else { Issue.record("Expected empty elements") }
  #expect(throws: AX.Failure.self) { try decode(nil, "AXURL") }
  do {
    let value = try decode(kCFBooleanTrue, "AXURL")
    _ = try AX.Attribute<URL>.url.decode(value)
    Issue.record("Expected decoder to reject a Boolean")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .malformedValue)
    #expect(failure.operation == "AXURL")
  }
  #expect(try AX.Attribute<Bool>.focused.decode(decode(kCFBooleanTrue, "AXFocused")))
  #expect(try !AX.Attribute<Bool>.selected.decode(decode(kCFBooleanFalse, "AXSelected")))
  #expect(throws: AX.Failure.self) { try decode(["not an element"] as CFArray, "AXChildren") }
  #expect(throws: AX.Failure.self) { try decode([element, "not an element"] as CFArray, "AXChildren") }
}

private final class ConcurrencyProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var running = false
  func enter() {
    lock.withLock {
      #expect(!running)
      running = true
    }
  }

  func leave() { lock.withLock { running = false } }
}

@Test func concurrentTransactionsAreSerializedOffMain() async throws {
  let probe = ConcurrencyProbe()
  let client = AX.Client(makeTransport: { Fixture() })
  try await withThrowingTaskGroup(of: Bool.self) { group in
    for _ in 0 ..< 20 {
      group.addTask {
        try await client.withApplication(processIdentifier: 42) { session in
          probe.enter()
          defer { probe.leave() }
          #expect(!Thread.isMainThread)
          return try session.windows().count == 2
        }
      }
    }
    for try await success in group { #expect(success) }
  }
}
