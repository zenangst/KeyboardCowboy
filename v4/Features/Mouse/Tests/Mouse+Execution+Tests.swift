import CoreGraphics
@testable import MouseFeature
import Testing

@MainActor
@Test func `mouse execution posts resolved target and returns posting result`() async throws {
  let point = CGPoint(x: -40, y: 60)
  var resolved = false
  var posts = 0
  let result = try await Mouse.execute(.rightClick, resolve: {
    resolved = true
    return point
  }, post: { kind, target in
    #expect(resolved)
    #expect(kind == .rightClick)
    #expect(target == point)
    posts += 1
    return false
  })
  #expect(posts == 1)
  #expect(!result)
}

@MainActor
@Test func `mouse execution skips posting on miss or resolution failure`() async throws {
  enum Failure: Error { case resolution }
  func unexpectedPost(_: Mouse.ClickKind, _: CGPoint) -> Bool {
    Issue.record("Unexpected mouse post")
    return true
  }
  let result = try await Mouse.execute(.click, resolve: { nil }, post: unexpectedPost)
  #expect(!result)
  await #expect(throws: Failure.resolution) {
    try await Mouse.execute(.click, resolve: { throw Failure.resolution }, post: unexpectedPost)
  }
}

@MainActor
@Test func `mouse execution does not post if cancelled during resolution`() async {
  let task = Task {
    try await Mouse.execute(.click, resolve: {
      withUnsafeCurrentTask { $0?.cancel() }
      return .zero
    }, post: { _, _ in
      Issue.record("Unexpected mouse post after cancellation")
      return true
    })
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}
