import CoreGraphics
@testable import HostInput
import Testing

@MainActor
@Test(arguments: [false, true])
func `saved mouse click requires a hit in the original window`(matchesWindow: Bool) async throws {
  let point = CGPoint(x: -30, y: 40)
  var submissions = 0
  let posted = try await HostInput.postSavedMouseClick(
    .init(kind: .rightClick(.focused(.center))), isFrontmost: { true }, focusedWindow: { 42 }, resolve: { _ in point },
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
    .init(), isFrontmost: { frontmost }, focusedWindow: { 42 }, resolve: { _ in .zero },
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
    .init(kind: .doubleClick(.focused(.center))), isFrontmost: { frontmost }, focusedWindow: { 42 }, resolve: { _ in .zero },
    matchesFocusedHit: { _, _ in true }, post: { kind, _, _, stillFrontmost in
      #expect(kind == .doubleClick)
      frontmost = false
      return stillFrontmost()
    },
  )
  #expect(!posted)
}
