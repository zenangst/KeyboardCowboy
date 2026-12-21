import ScriptingFeature
import Testing

@MainActor @Test func `idle executor shutdown is immediate and permanently rejects work`() async {
  let client = AppleScript.XPC(host: "com.example.unavailable", team: "ABCDEFGHIJ")
  let dispatcher = ScriptCommandDispatcher(.production, isolated: client)
  for _ in 0 ..< 2 {
    #expect(!client.prepareToQuit { Issue.record("Unexpected asynchronous shutdown") })
    await #expect(throws: CancellationError.self) {
      try await dispatcher.executeReviewedAppleScript(id: "stopped") { "return 1" }
    }
  }
}

@MainActor @Test func `interrupted reviewed AppleScript does not retry a submitted effect`() async {
  var trace: [String] = []
  let dispatcher = ScriptCommandDispatcher(routes: .init(
    appleScriptInline: { _, _ in
      MainActor.assertIsolated()
      trace.append("submitted")
      withUnsafeCurrentTask { $0?.cancel() }
      trace.append("returned")
      return "unconfirmed"
    },
    appleScriptFile: { _, _ in nil },
    jxaInline: { _ in nil },
    shellInline: { _ in nil },
    shellFile: { _ in nil },
    clearAppleScriptCache: {},
  ))
  let run = Task {
    try await dispatcher.executeReviewedAppleScript(id: "step") {
      trace.append("authorized")
      return "fixture"
    }
  }
  await #expect(throws: CancellationError.self) { try await run.value }
  #expect(trace == ["authorized", "submitted", "returned"])
}
