import Commands
import CoreGraphics
@testable import HostInput
import Testing

@MainActor
@Test(arguments: [false, true])
func `saved mouse click requires a hit in the original window`(matchesWindow: Bool) async throws {
  let point = CGPoint(x: -30, y: 40)
  var submissions = 0
  let posted = try await HostInput.postSavedMouseClick(
    .init(kind: .rightClick(.focused(.center))), focus: .init(isFrontmost: { true }, focusedWindow: { 42 }),
    resolve: { _ in point },
    matchesFocusedHit: { location, id in
      #expect(location == point)
      #expect(id == 42)
      return matchesWindow
    }, post: { kind, location, id, stillFrontmost in
      #expect(kind == .rightClick)
      #expect(location == point)
      #expect(id == 42)
      #expect(stillFrontmost())
      submissions += 1
      return true
    },
  )
  #expect(posted == matchesWindow)
  #expect(submissions == (matchesWindow ? 1 : 0))
}

@MainActor
@Test func `saved mouse click stops when the original application leaves during hit verification`() async throws {
  var frontmost = true
  let posted = try await HostInput.postSavedMouseClick(
    .init(), focus: .init(isFrontmost: { frontmost }, focusedWindow: { 42 }), resolve: { _ in .zero },
    matchesFocusedHit: { _, _ in
      frontmost = false
      return true
    }, post: { _, _, _, _ in
      Issue.record("Unexpected post")
      return true
    },
  )
  #expect(!posted)
}

@MainActor
@Test func `saved mouse click passes the final frontmost check to the poster`() async throws {
  var frontmost = true
  let posted = try await HostInput.postSavedMouseClick(
    .init(kind: .doubleClick(.focused(.center))), focus: .init(isFrontmost: { frontmost }, focusedWindow: { 42 }),
    resolve: { _ in .zero },
    matchesFocusedHit: { _, _ in true }, post: { kind, _, _, stillFrontmost in
      #expect(kind == .doubleClick)
      frontmost = false
      return stillFrontmost()
    },
  )
  #expect(!posted)
}

@MainActor
@Test(arguments: [false, true])
func `saved absolute click passes unchanged coordinates only to the absolute verifier`(enabled: Bool) async throws {
  let command = Command.Mouse(kind: .rightClick(.focused(.custom(x: -40, y: -20))), meta: .init(isEnabled: enabled))
  var submissions = 0
  let posted = try await HostInput.postSavedMouseClick(
    command,
    focus: .init(isFrontmost: { Issue.record("Unexpected relative focus check"); return false },
                 focusedWindow: { Issue.record("Unexpected relative window lookup"); return nil }),
    resolve: { _ in Issue.record("Unexpected relative anchor resolution"); return nil },
    matchesFocusedHit: { _, _ in Issue.record("Unexpected relative hit check"); return false },
    post: { _, _, _, _ in Issue.record("Unexpected relative post"); return false },
    postAbsolute: { kind, x, y in
      #expect(kind == .rightClick)
      #expect(x == -40 && y == -20)
      submissions += 1
      return true
    },
  )
  #expect(posted == enabled)
  #expect(submissions == (enabled ? 1 : 0))
}
