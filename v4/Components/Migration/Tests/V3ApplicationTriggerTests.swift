import Foundation
import Migration
import Testing

@Test func `application activation never narrows multiple targets or unsupported events`() throws {
  let entry = #"""
  {"id":"a","contexts":["launched","frontMost"],
  "application":{"bundleIdentifier":"example.app","bundleName":"App","path":"/App.app"}}
  """#
  func envelope(_ entries: String) -> Data { Data(#"{"application":[\#(entries)]}"#.utf8) }
  let activation = try #require(try V3ApplicationTrigger.singleActivation(from: envelope(entry)))
  #expect(activation.bundle == "example.app" && activation.contexts == ["launched", "frontMost"])
  for invalid in [
    entry + "," + entry,
    entry.replacingOccurrences(of: "frontMost", with: "launched"),
    entry.replacingOccurrences(of: "frontMost", with: "closed"),
    entry.replacingOccurrences(of: "frontMost", with: "resignFrontMost"),
    entry.replacingOccurrences(of: #""launched","frontMost""#, with: ""),
    entry.replacingOccurrences(of: #""id":"a""#, with: #""id":"a","extra":true"#),
  ] {
    #expect(try V3ApplicationTrigger.singleActivation(from: envelope(invalid)) == nil)
  }
}
