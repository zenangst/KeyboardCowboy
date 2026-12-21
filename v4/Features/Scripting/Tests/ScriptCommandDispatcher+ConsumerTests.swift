import Foundation
import ScriptingFeature
import Testing

private enum RouteError: Error, Equatable { case failure }

private func routes() -> ScriptCommandDispatcher.Routes {
  .init(
    appleScriptInline: { "apple-inline:\($0):\($1)" },
    appleScriptFile: { "apple-file:\($0):\($1)" },
    jxaInline: { "jxa:\($0)" },
    shellInline: { "shell-inline:\($0)" },
    shellFile: { "shell-file:\($0)" },
    clearAppleScriptCache: {},
  )
}

@Test func `public dispatcher routes every combination`() async throws {
  let dispatcher = ScriptCommandDispatcher(routes: routes())
  let interpolation = ScriptInterpolation([
    .init(token: "$A", value: "$B"),
    .init(token: "$B", value: "value"),
  ])
  let cases: [(ScriptRequest, String)] = [
    (.init(id: "id", kind: .appleScript(.regular), source: .inline("$A $UNKNOWN")), "apple-inline:value $UNKNOWN:id"),
    (.init(id: "id", kind: .appleScript(.jxa), source: .inline("$A")), "jxa:value"),
    (.init(id: "id", kind: .appleScript(.regular), source: .path("/tmp/$A")), "apple-file:/tmp/$A:id"),
    (.init(id: "id", kind: .appleScript(.jxa), source: .path("/tmp/$A")), "apple-file:/tmp/$A:id"),
    (.init(id: "id", kind: .shellScript, source: .inline("$A")), "shell-inline:value"),
    (.init(id: "id", kind: .shellScript, source: .path("/tmp/$A")), "shell-file:/tmp/value"),
  ]
  for (request, expected) in cases {
    let result = try await dispatcher.execute(request, interpolation: interpolation)
    #expect(result == expected)
  }
}

@Test func `public dispatcher preserves nil and errors`() async throws {
  var injected = routes()
  injected.jxaInline = { _ in nil }
  injected.shellFile = { _ in throw RouteError.failure }
  let dispatcher = ScriptCommandDispatcher(routes: injected)
  let result = try await dispatcher.execute(.init(id: "x", kind: .appleScript(.jxa), source: .inline("")))
  #expect(result == nil)
  await #expect(throws: RouteError.failure) {
    try await dispatcher.execute(.init(id: "x", kind: .shellScript, source: .path("x")))
  }
}

@Test(arguments: ["", "/synthetic/example.scpt\u{0}.suffix"])
func `dispatcher rejects invalid apple script file path`(_ path: String) async {
  var injected = routes()
  injected.appleScriptFile = { _, _ in
    Issue.record("Invalid path reached the AppleScript file route")
    return nil
  }
  let dispatcher = ScriptCommandDispatcher(routes: injected)
  await #expect(throws: CocoaError(.fileReadInvalidFileName)) {
    try await dispatcher.execute(.init(id: "file", kind: .appleScript(.regular), source: .path(path)))
  }
}

@Test @MainActor func `public dispatcher production construction`() async {
  let dispatcher = ScriptCommandDispatcher(.production)
  await dispatcher.clearAppleScriptCache()
}
