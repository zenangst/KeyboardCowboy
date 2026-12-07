import Commands
import CoreGraphics
import Foundation
@testable import MouseFeature
import Testing

@Test(arguments: [
  (#"{"click":{"_0":{"focused":{"_0":{"center":{}}}}}}"#, Mouse.ClickKind.click, Mouse.Anchor.center),
  (#"{"doubleClick":{"_0":{"focused":{"_0":{"trailing":{}}}}}}"#, .doubleClick, .trailing),
  (#"{"rightClick":{"_0":{"focused":{"_0":{"custom":{"x":-12,"y":34}}}}}}"#, .rightClick, .custom(x: -12, y: 34)),
])
func legacyMousePayloadPreservesExecutionTarget(
  _ kindJSON: String, _ expectedKind: Mouse.ClickKind, _ expectedAnchor: Mouse.Anchor,
) throws {
  let data = Data("""
  {"kind":\(kindJSON),"meta":{"id":"mouse-fixture","name":"Test","enabled":false}}
  """.utf8)
  let decoder = JSONDecoder()
  let command = try decoder.decode(Command.Mouse.self, from: data)
  let (kind, anchor) = Mouse.executionTarget(for: command.kind)
  #expect(kind == expectedKind)
  #expect(anchor == expectedAnchor)
  #expect(!command.isEnabled)
  #expect(try decoder.decode(Command.Mouse.self, from: JSONEncoder().encode(command)) == command)
}

@MainActor
@Test(arguments: [
  Command.Mouse(kind: .doubleClick(.focused(.center))),
  .init(kind: .rightClick(.focused(.center))),
  .init(kind: .click(.focused(.custom(x: 20, y: 30)))),
  .init(meta: .init(isEnabled: false)),
])
func `unsupported saved mouse click skips resolution`(_ command: Command.Mouse) async throws {
  let result = try await Mouse.executeSavedClick(command, resolve: { _ in
    Issue.record("Unexpected target resolution")
    return .zero
  }, submitVerifiedClick: { _ in
    Issue.record("Unexpected click")
    return true
  })
  #expect(!result)
}

@MainActor
@Test func `saved mouse click forwards relative anchor and resolved point`() async throws {
  let point = CGPoint(x: -30, y: 20)
  var submissions: [CGPoint] = []
  let result = try await Mouse.executeSavedClick(.init(kind: .click(.focused(.top))), resolve: { anchor in
    #expect(anchor == .top)
    return point
  }, submitVerifiedClick: {
    submissions.append($0)
    return true
  })
  #expect(result)
  #expect(submissions == [point])
}
