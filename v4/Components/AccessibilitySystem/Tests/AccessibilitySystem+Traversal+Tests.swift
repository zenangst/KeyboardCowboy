@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test func `native decoder validates geometry without remote calls`() throws {
  var position = CGPoint(x: -140, y: 40)
  var size = CGSize(width: 30, height: 10)
  var range = CFRange(location: 0, length: 1)

  let axPosition = try #require(AXValueCreate(.cgPoint, &position))
  let axSize = try #require(AXValueCreate(.cgSize, &size))
  let axRange = try #require(AXValueCreate(.cfRange, &range))
  let positionAttribute = AXS.Attribute<CGPoint>.position
  let sizeAttribute = AXS.Attribute<CGSize>.size
  let decodedPosition = try AXS.NativeTransport.decode(axPosition, operation: "AXPosition")
  #expect(try positionAttribute.decode(decodedPosition) == position)
  #expect(try sizeAttribute.decode(AXS.NativeTransport.decode(axSize, operation: "AXSize")) == size)
  #expect(throws: AXS.Failure.self) { try sizeAttribute.decode(decodedPosition) }
  let rangeValue = try AXS.NativeTransport.decode(axRange, operation: kAXSelectedTextRangeAttribute)
  #expect(try AXS.Attribute<NSRange>.selectedTextRange.decode(rangeValue) == NSRange(location: 0, length: 1))
  #expect(throws: AXS.Failure.self) { try positionAttribute.decode(rangeValue) }
}

@Test(arguments: [0, 3])
func `focused element requests bounds for caret or selection`(_ length: Int) async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.selectedRange = NSRange(location: 4, length: length)
    return fixture
  })
  let bounds = try await client.withFocusedElement { focused in
    try focused.bounds(for: focused.read(.selectedTextRange))
  }
  #expect(bounds == CGRect(x: -140, y: 40, width: length * 8, height: 10))
}

@Test func `native decoder validates range and bounds payloads`() throws {
  let operation = kAXBoundsForRangeParameterizedAttribute
  var rect = CGRect(x: -200, y: -10, width: 0, height: 16)
  let value = try #require(AXValueCreate(.cgRect, &rect))
  guard case let .rect(bounds) = try AXS.NativeTransport.decode(value, operation: operation) else {
    Issue.record("Expected typed bounds")
    return
  }

  #expect(bounds == rect)

  rect = CGRect(x: -1, y: -1, width: -1, height: -1)
  let sentinel = try #require(AXValueCreate(.cgRect, &rect))
  #expect(throws: AXS.Failure.self) { try AXS.NativeTransport.decode(sentinel, operation: operation) }
  var malformedRange = CFRange(location: -1, length: 0)
  let range = try #require(AXValueCreate(.cfRange, &malformedRange))
  #expect(throws: AXS.Failure.self) { try AXS.NativeTransport.decode(range, operation: kAXSelectedTextRangeAttribute) }
}

@Test func `hit test preserves no value and does not call operation`() async {
  let client = AXS.Client(makeTransport: { Fixture() })
  do {
    try await client.withElement(at: .zero) { _ in Issue.record("Unexpected hit") }
    Issue.record("Expected hit-test failure")
  } catch let failure as AXS.Failure {
    #expect(failure.kind == .noValue)
    #expect(failure.operation == "elementAtPosition")
    #expect(failure.rawAXStatus == AXError.noValue.rawValue)
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
}

@Test func `native hit test rejects invalid coordinates before AX call`() {
  #expect(throws: AXS.Failure.self) {
    try AXS.NativeTransport().element(at: CGPoint(x: CGFloat.infinity, y: 0))
  }
}

@Test func `missing selection is not an empty selection`() async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.missingSelection = true
    return fixture
  })
  do {
    _ = try await client.withFocusedElement { try $0.read(.selectedText) }
    Issue.record("Expected no selected text value")
  } catch let failure as AXS.Failure {
    #expect(failure.kind == .noValue)
    #expect(failure.operation == "AXSelectedText")
  }
}

@Test func `ordered windows and typed reads`() async throws {
  let client = AXS.Client(makeTransport: { Fixture() })
  let urls = try await client.withApplication(processIdentifier: 42) { session in
    try session.windows().map { try session.read(.url, of: $0).absoluteString }
  }
  #expect(urls == ["https://example.com/first", "https://example.com/second"])
}

@Test func `typed URL read rejects string`() async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.stringURL = true
    return fixture
  })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      try session.read(.url, of: session.application)
    }
    Issue.record("Expected URL read to reject a string")
  } catch let failure as AXS.Failure {
    #expect(failure.kind == .malformedValue)
    #expect(failure.operation == "AXURL")
  }
}

@Test(arguments: [0, 1, 2])
func `focused selection requires one file in the focused window`(count: Int) async throws {
  let client = AXS.Client(makeTransport: {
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

@Test func `root inclusion and preorder`() async throws {
  let client = AXS.Client(makeTransport: { Fixture() })
  let values = try await client.withApplication(processIdentifier: 42) { session in
    let root = try session.windows()[0]
    let included = try session.firstValue(
      of: .url,
      atRole: .webArea,
      under: root,
      includingRoot: true,
      missingValue: .skipNoValueOrUnsupported,
    )
    let excluded = try session.firstValue(
      of: .url,
      atRole: .webArea,
      under: root,
      includingRoot: false,
      missingValue: .skipNoValueOrUnsupported,
    )
    return [included?.lastPathComponent, excluded?.lastPathComponent]
  }
  #expect(values == ["first", "nested"])
}

@Test func `missing value prunes matched role but not siblings`() async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.missingFirstURL = true
    return fixture
  })
  let result = try await client.withApplication(processIdentifier: 42) { session in
    try session.firstValue(
      of: .url,
      atRole: .webArea,
      under: session.application,
      includingRoot: true,
      missingValue: .skipNoValueOrUnsupported,
    )
  }
  #expect(result?.lastPathComponent == "second")
}

@Test func `failed enumeration preserves status`() async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.failWindows = true
    return fixture
  })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { try $0.windows().count }
    Issue.record("Expected enumeration failure")
  } catch let failure as AXS.Failure {
    #expect(failure.kind == .cannotComplete)
    #expect(failure.rawAXStatus == -25204)
  }
}

@Test func `raise uses window handle and checks cancellation before dispatch`() throws {
  let queue = DispatchQueue(label: "AccessibilitySystemTests.raise")
  try queue.sync {
    let fixture = Fixture()
    let request = AXS.Request()
    let session = try AXS.Session(
      pid: 42,
      transport: fixture,
      timeout: 0.25,
      queue: queue,
      request: request,
    )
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

@Test func `failed raise preserves status`() async throws {
  let client = AXS.Client(makeTransport: {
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
  } catch let failure as AXS.Failure {
    #expect(failure.kind == .actionUnsupported)
    #expect(failure.operation == kAXRaiseAction)
    #expect(failure.rawAXStatus == AXError.actionUnsupported.rawValue)
  }
}

@Test func `timeout setup failure is not ignored`() async {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.failTimeout = true
    return fixture
  })
  await #expect(throws: AXS.Failure.self) {
    try await client.withApplication(processIdentifier: 42) { _ in true }
  }
}

@Test func `malformed values are not missing`() async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.malformedRole = true
    return fixture
  })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      try session.firstValue(
        of: .url,
        atRole: .webArea,
        under: session.application,
        includingRoot: true,
        missingValue: .skipNoValueOrUnsupported,
      )
    }
    Issue.record("Expected malformed value failure")
  } catch let failure as AXS.Failure {
    #expect(failure.kind == .malformedValue)
  }
}

@Test func `cycles terminate and no match is nil`() async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.cycle = true
    return fixture
  })
  let result = try await client.withApplication(processIdentifier: 42) { session in
    try session.firstValue(
      of: .url,
      atRole: .button,
      under: session.application,
      includingRoot: true,
      missingValue: .skipNoValueOrUnsupported,
    )
  }
  #expect(result == nil)
}

@Test func `budget exhaustion is not no match`() async throws {
  let client = AXS.Client(makeTransport: { Fixture() })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      try session.firstValue(
        of: .url,
        atRole: .button,
        under: session.application,
        includingRoot: true,
        missingValue: .skipNoValueOrUnsupported,
        budget: .init(maximumNodes: 1),
      )
    }
    Issue.record("Expected budget failure")
  } catch let failure as AXS.Failure {
    #expect(failure.kind == .traversalLimitReached)
  }
}

@Test func `traversal budgets do not set timeouts on unvisited children`() throws {
  let queue = DispatchQueue(label: "AccessibilitySystemTests.traversal")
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

    for budget in [AXS.TraversalBudget(maximumNodes: 1), .init(maximumDepth: 0)] {
      #expect(throws: AXS.Failure.self) {
        try session.firstValue(
          of: .url,
          atRole: .webArea,
          under: session.application,
          includingRoot: true,
          missingValue: .skipNoValueOrUnsupported,
          budget: budget,
        )
      }
      #expect(fixture.timeoutHandles == [fixture.app])
    }
    let match = try session.firstValue(
      of: .url,
      atRole: .webArea,
      under: session.application,
      includingRoot: true,
      missingValue: .skipNoValueOrUnsupported,
      budget: .init(maximumNodes: 2),
    )
    #expect(match?.lastPathComponent == "first")
    #expect(fixture.timeoutHandles == [fixture.app, fixture.first])
  }
}
