import Carbon
import Testing
import TextFeature

@Test @MainActor func `instant cancelled direct insertion does not paste`() async {
  let instant = TextInstant(
    insertDirectly: { _ in throw CancellationError() },
    clearPasteboard: { Issue.record("Unexpected pasteboard clear") },
    writePasteboard: { _ in Issue.record("Unexpected pasteboard write") },
    post: { _, _, _ in Issue.record("Unexpected key post") },
  )
  await #expect(throws: CancellationError.self) {
    try await instant.run(TextExecution(input: "hello"))
  }
}

@Test @MainActor func `instant fallback preserves effect order`() async throws {
  var log: [String] = []
  let instant = TextInstant(
    insertDirectly: { log.append("direct:\($0)"); return false },
    clearPasteboard: { log.append("clear") },
    writePasteboard: { log.append("write:\($0)") },
    post: { log.append("post:\($0):\($1):\($2.rawValue)") },
    observeText: { log.append("text:\($0)") },
    observeReturn: { log.append("return") },
    sleep: { log.append("sleep:\($0)") },
  )
  try await instant.run(TextExecution(input: "hello", actions: [.insertEnter]))
  #expect(log == ["direct:hello", "clear", "write:hello", "text:hello", "sleep:0.1 seconds",
                  "post:\(kVK_ANSI_V):down:4", "post:\(kVK_ANSI_V):up:4", "return", "sleep:0.05 seconds",
                  "post:\(kVK_Return):down:0", "post:\(kVK_Return):up:0"])
}

@Test @MainActor func `instant direct insertion skips paste and can add return`() async throws {
  var log: [String] = []
  let instant = TextInstant(
    insertDirectly: { log.append("direct:\($0)"); return true },
    clearPasteboard: { log.append("clear") },
    writePasteboard: { _ in log.append("write") },
    post: { code, event, _ in log.append("post:\(code):\(event)") },
    observeText: { _ in log.append("text") },
    observeReturn: { log.append("return") },
    sleep: { log.append("sleep:\($0)") },
  )
  try await instant.run(TextExecution(input: "hello", actions: [.insertEnter]))
  #expect(log == ["direct:hello", "return", "sleep:0.05 seconds", "post:\(kVK_Return):down", "post:\(kVK_Return):up"])
}

@Test @MainActor func `instant cancellation stops before paste`() async {
  var log: [String] = []
  let instant = TextInstant(
    insertDirectly: { _ in false },
    clearPasteboard: { log.append("clear") },
    writePasteboard: { _ in log.append("write") },
    post: { _, _, _ in log.append("post") },
    observeReturn: { log.append("return") },
    sleep: { _ in throw CancellationError() },
  )
  await #expect(throws: CancellationError.self) {
    try await instant.run(TextExecution(input: "hello", actions: [.insertEnter]))
  }
  #expect(log == ["clear", "write"])
}

@Test @MainActor func `instant empty input does nothing`() async throws {
  var called = false
  let instant = TextInstant(
    insertDirectly: { _ in called = true; return false },
    clearPasteboard: { called = true },
    writePasteboard: { _ in called = true },
    post: { _, _, _ in called = true },
    observeReturn: { called = true },
  )
  try await instant.run(TextExecution(input: "", actions: [.insertEnter]))
  #expect(!called)
}

@Test(arguments: 0 ..< 4) @MainActor func `instant post failures stop subsequent effects`(failureIndex: Int) async {
  enum Failure: Error { case post }
  var log: [String] = []
  var postCount = 0
  let instant = TextInstant(
    insertDirectly: { _ in false },
    clearPasteboard: { log.append("clear") },
    writePasteboard: { _ in log.append("write") },
    post: { code, event, _ in
      log.append("post:\(code):\(event)")
      defer { postCount += 1 }
      if postCount == failureIndex { throw Failure.post }
    },
    observeReturn: { log.append("return") },
    sleep: { log.append("sleep:\($0)") },
  )
  await #expect(throws: Failure.post) {
    try await instant.run(TextExecution(input: "x", actions: [.insertEnter]))
  }
  let effects = ["clear", "write", "sleep:0.1 seconds", "post:\(kVK_ANSI_V):down", "post:\(kVK_ANSI_V):up",
                 "return", "sleep:0.05 seconds", "post:\(kVK_Return):down", "post:\(kVK_Return):up"]
  let end = [4, 5, 8, 9][failureIndex]
  #expect(log == Array(effects.prefix(end)))
}

@Test @MainActor func `instant return sleep cancellation stops return posts`() async {
  var log: [String] = []
  let instant = TextInstant(
    insertDirectly: { _ in true },
    clearPasteboard: { log.append("clear") },
    writePasteboard: { _ in log.append("write") },
    post: { _, _, _ in log.append("post") },
    observeReturn: { log.append("return") },
    sleep: { _ in throw CancellationError() },
  )
  await #expect(throws: CancellationError.self) {
    try await instant.run(TextExecution(input: "x", actions: [.insertEnter]))
  }
  #expect(log == ["return"])
}
