@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test func `element search prunes subtrees and preserves sibling order`() async throws {
  let client = AXS.Client(makeTransport: { Fixture() })
  let path = try await client.withApplication(processIdentifier: 42) { session in
    var visited: [String] = []
    let result = try session.firstElement(
      under: session.application,
      includingRoot: false,
      missingChildren: .skipNoValueOrUnsupported,
    ) { element in
      let path = try session.read(.url, of: element).lastPathComponent
      visited.append(path)
      return path == "first" ? .prune : .match
    }
    #expect(visited == ["first", "second"])
    return try result.map { try session.read(.url, of: $0).lastPathComponent }
  }
  #expect(path == "second")
}

@Test func `element search budget stops before calling visitor for another node`() async {
  let client = AXS.Client(makeTransport: { Fixture() })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      let result = try session.firstElement(
        under: session.application,
        includingRoot: false,
        missingChildren: .skipNoValueOrUnsupported,
        budget: .init(maximumNodes: 1),
      ) { _ in
        Issue.record("Visitor called beyond node budget")
        return .match
      }
      return result != nil
    }
    Issue.record("Expected traversal limit failure")
  } catch let failure as AXS.Failure {
    #expect(failure.kind == .traversalLimitReached)
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
}

@Test func `invalid timeout is rejected`() async {
  let client = AXS.Client(configuration: .init(messagingTimeout: .zero), makeTransport: { Fixture() })
  await #expect(throws: AXS.Failure.self) {
    try await client.withApplication(processIdentifier: 42) { _ in true }
  }
}

@Test func `cancellation before dispatch`() async {
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await AXS.Client(makeTransport: { Fixture() })
      .withApplication(processIdentifier: 42) { _ in true }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func `cancellation during read is observed after IPC`() async {
  let (started, continuation) = AsyncStream<Void>.makeStream()
  let release = DispatchSemaphore(value: 0)
  let client = AXS.Client(makeTransport: {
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

@Test func `strict missing policy throws`() async throws {
  let client = AXS.Client(makeTransport: {
    let fixture = Fixture()
    fixture.missingFirstURL = true
    return fixture
  })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      try session.firstValue(
        of: .url,
        atRole: .webArea,
        under: session.application,
        includingRoot: true,
        missingValue: .fail,
      )
    }
    Issue.record("Expected missing-value failure")
  } catch let failure as AXS.Failure {
    #expect(failure.kind == .noValue)
  }
}

@Test func `expired and foreign elements are rejected`() async throws {
  let client = AXS.Client(makeTransport: { Fixture() })
  try await client.withApplication(processIdentifier: 42) { session in
    let foreign = AXS.Element(key: UUID(), scope: UUID())
    #expect(throws: AXS.Failure.self) { try session.read(.role, of: foreign) }
    session.invalidate()
    #expect(throws: AXS.Failure.self) { try session.windows() }
  }
}

@Test func `depth and elapsed budgets throw`() async throws {
  for (budget, operation) in [
    (AXS.TraversalBudget(maximumDepth: 0), "traversalDepth"),
    (AXS.TraversalBudget(maximumNodes: 1), "traversalNodes"),
    (
      AXS.TraversalBudget(elapsedLimit: .init(secondsComponent: 0, attosecondsComponent: 1)),
      "traversalDeadline",
    ),
  ] {
    let client = AXS.Client(makeTransport: { Fixture() })
    do {
      _ = try await client.withApplication(processIdentifier: 42) { session in
        try session.firstValue(
          of: .url,
          atRole: .button,
          under: session.application,
          includingRoot: true,
          missingValue: .skipNoValueOrUnsupported,
          budget: budget,
        )
      }
      Issue.record("Expected budget exhaustion")
    } catch let failure as AXS.Failure {
      #expect(failure.kind == .traversalLimitReached)
      #expect(failure.operation == operation)
    }
  }
}

@Test func `role decoder preserves an unrecognized role`() throws {
  let role = try AXS.Attribute<AXS.Role>.role.decode(.string("AXExampleCustomRole"))
  #expect(role.rawValue == "AXExampleCustomRole")
}

@Test func `native decoder validates CF types without remote calls`() throws {
  let decode = AXS.NativeTransport.decode
  if case let .string(value) = try decode("AXWebArea" as CFString, "AXRole") {
    #expect(value == "AXWebArea")
  } else { Issue.record("Expected string") }
  let url = try #require(URL(string: "https://example.com"))
  if case let .url(value) = try decode(url as CFURL, "AXURL") {
    #expect(value == url)
  } else { Issue.record("Expected URL") }
  let element = AXUIElementCreateApplication(getpid())
  if case let .elements(values) = try decode([element] as CFArray, "AXChildren") {
    #expect(values.count == 1)
    #expect(values[0].native.map { CFEqual($0, element) } == true)
  } else { Issue.record("Expected elements") }
  if case let .elements(values) = try decode([] as CFArray, "AXChildren") {
    #expect(values.isEmpty)
  } else { Issue.record("Expected empty elements") }
  #expect(throws: AXS.Failure.self) { try decode(nil, "AXURL") }
  do {
    let value = try decode(kCFBooleanTrue, "AXURL")
    _ = try AXS.Attribute<URL>.url.decode(value)
    Issue.record("Expected decoder to reject a Boolean")
  } catch let failure as AXS.Failure {
    #expect(failure.kind == .malformedValue)
    #expect(failure.operation == "AXURL")
  }
  #expect(try AXS.Attribute<Bool>.focused.decode(decode(kCFBooleanTrue, "AXFocused")))
  #expect(try !AXS.Attribute<Bool>.selected.decode(decode(kCFBooleanFalse, "AXSelected")))
  #expect(throws: AXS.Failure.self) { try decode(["not an element"] as CFArray, "AXChildren") }
  #expect(throws: AXS.Failure.self) { try decode([element, "not an element"] as CFArray, "AXChildren") }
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

@Test func `concurrent transactions are serialized off main`() async throws {
  let probe = ConcurrencyProbe()
  let client = AXS.Client(makeTransport: { Fixture() })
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
