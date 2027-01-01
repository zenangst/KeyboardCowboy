@testable import ServiceApp
import Testing

@MainActor
struct ApplicationSpaceFocusFailureTests {
  private enum Attempt: CaseIterable {
    case notSubmitted, stale, failed, confirmed
  }

  @Test(arguments: Attempt.allCases)
  private func `only a submitted and current focus failure reports without falling back`(_ attempt: Attempt)
    async throws {
    var reports = 0
    func open() async throws -> Bool {
      try await ApplicationSpaceOpen.perform(focus: {
        try await ApplicationSpaceOpen.finishFocus(beforeSubmitting: nil, submit: { check in
          if attempt != .notSubmitted { try check?() }
          return attempt == .confirmed
        }, isCurrent: { attempt != .stale }, onUnconfirmed: {
          reports += 1
        })
      }, fallbackAuthorized: true, fallback: {
        Issue.record("Unconfirmed focus must not fall back to launch")
        return false
      })
    }

    if attempt == .confirmed {
      #expect(try await open())
    } else {
      await #expect(throws: ApplicationSpaceOpen.Failure.windowNotFocused) { try await open() }
    }
    #expect(reports == (attempt == .failed ? 1 : 0))
  }

  @Test func `a rejected submission check never reports a focus failure`() async {
    struct Rejected: Error {}

    await #expect(throws: Rejected.self) {
      try await ApplicationSpaceOpen.finishFocus(beforeSubmitting: { throw Rejected() }, submit: { check in
        try check?()
        return false
      }, isCurrent: { true }, onUnconfirmed: {
        Issue.record("Rejected focus was never submitted")
      })
    }
  }
}
