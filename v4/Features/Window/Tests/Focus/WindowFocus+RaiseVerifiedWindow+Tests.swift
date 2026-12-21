@testable import AccessibilitySystem
import CoreGraphics
import Testing
@testable import WindowFeature

@Test func `verified raise performs only the exact target after revalidation`() throws {
  var calls: [String] = []
  let accepted = try Operation.RaiseVerifiedWindow.run(
    id: 42, windows: { ["other", "target"] },
    identity: {
      calls.append($0)
      return $0 == "target" ? 42 : 12
    },
    isCurrent: {
      calls.append("revalidate")
      return true
    },
    raise: { calls.append("raise:\($0)") },
  )
  #expect(accepted == .raised)
  #expect(calls == ["other", "target", "target", "revalidate", "raise:target"])
}

@Test func `verified raise does nothing for missing duplicate stale or changed identity`() throws {
  struct Fixture {
    let count: Int
    let ids: [CGWindowID]
    let current: Bool
  }
  let cases: [Fixture] = [
    .init(count: 1, ids: [12], current: true), .init(count: 2, ids: [42, 42], current: true),
    .init(count: 1, ids: [42, 12], current: true), .init(count: 1, ids: [42, 42], current: false),
  ]
  for fixture in cases {
    var reads = 0
    let accepted = try Operation.RaiseVerifiedWindow.run(
      id: 42, windows: { Array(0 ..< fixture.count) },
      identity: { _ in
        defer { reads += 1 }
        return fixture.ids[min(reads, fixture.ids.count - 1)]
      },
      isCurrent: { fixture.current },
      raise: { _ in Issue.record("Unverified target must not be raised") },
    )
    #expect(accepted == .stale)
  }
}

@Test func `verified raise distinguishes an ineligible target from A stale selection`() throws {
  for current in [true, false] {
    let result = try Operation.RaiseVerifiedWindow.run(
      id: 42, windows: { [42] }, identity: { _ in 42 }, isCurrent: { current },
      isEligible: { _ in false },
      raise: { _ in Issue.record("An ineligible target must not be raised") },
    )
    #expect(result == (current ? .ineligible : .stale))
  }
}

@Test(arguments: [AccessibilitySystem.Failure.Kind.attributeUnsupported, .actionUnsupported])
func `verified raise reports an unsupported action`(_ kind: AccessibilitySystem.Failure.Kind) throws {
  let result = try Operation.RaiseVerifiedWindow.run(
    id: 42, windows: { [42] }, identity: { _ in 42 }, isCurrent: { true },
    raise: { _ in throw AccessibilitySystem.Failure(kind, operation: "AXRaise") },
  )
  #expect(result == .unsupported)
}

@Test func `verified raise propagates other raise failures`() {
  #expect(throws: AccessibilitySystem.Failure.self) {
    try Operation.RaiseVerifiedWindow.run(
      id: 42, windows: { [42] }, identity: { _ in 42 }, isCurrent: { true },
      raise: { _ in throw AccessibilitySystem.Failure(.cannotComplete, operation: "AXRaise") },
      activateFocused: { _ in
        Issue.record("Unexpected failures must not trigger activation")
        return false
      },
    )
  }
}

@Test(arguments: [true, false])
func `fallback activation revalidates the selected window`(_ stillCurrent: Bool) throws {
  var raised = false
  var activated: [Int] = []
  let result = try Operation.RaiseVerifiedWindow.run(
    id: 42, windows: { [12, 42] }, identity: { CGWindowID($0) }, isCurrent: { !raised || stillCurrent },
    raise: { _ in
      raised = true
      throw AccessibilitySystem.Failure(.attributeUnsupported, operation: "AXRaise")
    },
    activateFocused: {
      activated.append($0)
      return true
    },
  )
  #expect(result == (stillCurrent ? .activated : .stale))
  #expect(activated == (stillCurrent ? [42] : []))
}

@Test func `verified raise checks cancellation after revalidation`() async {
  let task = Task {
    try Operation.RaiseVerifiedWindow.run(
      id: 42, windows: { [42] }, identity: { _ in 42 },
      isCurrent: {
        withUnsafeCurrentTask { $0?.cancel() }
        return true
      },
      raise: { _ in Issue.record("Cancelled target must not be raised") },
    )
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}
