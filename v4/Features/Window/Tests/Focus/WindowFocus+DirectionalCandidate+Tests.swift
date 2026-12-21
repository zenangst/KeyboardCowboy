@testable import AccessibilitySystem
import CoreGraphics
import Testing
@testable import WindowFeature

@Test func `unresponsive window enumeration is A directional miss`() throws {
  let result = try Operation.DirectionalFocus.resolveCandidate {
    throw AccessibilitySystem.Failure(.cannotComplete, operation: "AXWindows", rawAXStatus: -25204)
  }
  #expect(result == nil)
}

@Test func `directional candidate resolution does not hide other failures`() {
  for (kind, operation) in [
    (AccessibilitySystem.Failure.Kind.apiDisabled, "AXWindows"),
    (.cannotComplete, "AXRaise"),
  ] {
    let failure = #expect(throws: AccessibilitySystem.Failure.self) {
      try Operation.DirectionalFocus.resolveCandidate {
        throw AccessibilitySystem.Failure(kind, operation: operation)
      }
    }
    #expect(failure?.kind == kind)
    #expect(failure?.operation == operation)
  }
  #expect(throws: CancellationError.self) {
    try Operation.DirectionalFocus.resolveCandidate { throw CancellationError() }
  }
}
