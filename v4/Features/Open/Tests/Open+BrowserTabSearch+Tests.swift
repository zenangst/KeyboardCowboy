import Foundation
import OpenFeature
import Testing

@Test(arguments: [String?.none, "0", "other", "-1 "])
func `tab search accepts non failure results`(_ result: String?) async throws {
  let search = Open.BrowserTabSearch { _, _, _ in result }
  try await search.search("https://example.com", applicationName: "Safari", checkCancellation: false)
}

@Test func `tab search builds escaped script and forwards arguments`() async throws {
  let recorder = ScriptRecorder()
  let search = Open.BrowserTabSearch { name, source, cancellation in
    await recorder.record(name, source, cancellation)
    return "0"
  }
  try await search.search("https://example.com/\"a\\b", applicationName: "Browser \"A\\B", checkCancellation: true)
  let calls = await recorder.scripts
  #expect(calls.count == 1)
  let call = try #require(calls.first)
  #expect(UUID(uuidString: call.name) != nil)
  #expect(call.source.contains("property matchingURL : \"https://example.com/\\\"a\\\\b\""))
  #expect(call.source.contains("tell application \"Browser \\\"A\\\\B\""))
  #expect(call.source.contains("if item y of tmp contains matchingURL then"))
  #expect(call.checkCancellation)
}

@Test func `tab search signals no match and propagates script errors`() async {
  enum Failure: Error { case script }
  let noMatch = Open.BrowserTabSearch { _, _, _ in "-1" }
  await #expect(throws: Open.BrowserTabSearch.SearchError.couldNotFindOpenURL) {
    try await noMatch.search("url", applicationName: "Safari", checkCancellation: false)
  }
  let failing = Open.BrowserTabSearch { _, _, _ in throw Failure.script }
  await #expect(throws: Failure.self) {
    try await failing.search("url", applicationName: "Safari", checkCancellation: false)
  }
}
