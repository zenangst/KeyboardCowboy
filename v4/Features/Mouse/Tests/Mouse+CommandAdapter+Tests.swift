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
func `legacy mouse payload preserves execution target`(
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
  Command.Mouse(kind: .click(.focused(.custom(x: 20, y: 30)))),
  .init(kind: .rightClick(.focused(.custom(x: 20, y: 30)))),
  .init(kind: .doubleClick(.focused(.custom(x: 20, y: 30)))),
  .init(meta: .init(isEnabled: false)),
])
func `unsupported saved mouse click skips resolution`(_ command: Command.Mouse) async throws {
  let result = try await Mouse.executeSavedClick(command, resolve: { _ in
    Issue.record("Unexpected target resolution")
    return .zero
  }, submitVerifiedClick: { _, _ in
    Issue.record("Unexpected click")
    return true
  })
  #expect(!result)
}

@MainActor @Test func `disabled custom point never reaches an available absolute submitter`() async throws {
  let command = Command.Mouse(kind: .click(.focused(.custom(x: -40, y: 20))), meta: .init(isEnabled: false))
  let result = try await Mouse.executeSavedClick(command, resolve: { _ in
    Issue.record("Unexpected target resolution")
    return nil
  }, submitVerifiedAbsoluteClick: { _, _, _ in
    Issue.record("Unexpected absolute click")
    return true
  }, submitVerifiedClick: { _, _ in
    Issue.record("Unexpected relative click")
    return true
  })
  #expect(!result)
}

@MainActor
@Test(arguments: [
  (Command.Mouse.Kind.click(.focused(.top)), Mouse.ClickKind.click),
  (.rightClick(.focused(.top)), .rightClick),
  (.doubleClick(.focused(.top)), .doubleClick),
])
func `saved mouse click forwards relative anchor kind and resolved point`(
  commandKind: Command.Mouse.Kind, expectedKind: Mouse.ClickKind,
) async throws {
  let point = CGPoint(x: -30, y: 20)
  var submissions: [CGPoint] = []
  let result = try await Mouse.executeSavedClick(.init(kind: commandKind), resolve: { anchor in
    #expect(anchor == .top)
    return point
  }, submitVerifiedClick: { kind, location in
    #expect(kind == expectedKind)
    submissions.append(location)
    return true
  })
  #expect(result)
  #expect(submissions == [point])
}
