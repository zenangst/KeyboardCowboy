import Foundation
import Migration
import Testing

@Test(arguments: [#""scpt""#, #"{"appleScript":{"variant":{"regular":{}}}}"#])
func `regular inline AppleScript preserves literal source and output metadata`(_ kind: String) throws {
  let json = #"""
  {"scriptCommand":{"kind":\#(kind),"source":{"inline":{"_0":"  -- e\u0301\r\nreturn \"$literal\"\n"}},
  "meta":{"id":"step","name":"Script","enabled":false,"delay":125,"variableName":"out","notification":"capsule"}}}
  """#
  let script = try #require(try V3AppleScript.inline(Data(json.utf8)))
  guard case let .inline(source) = script.source else {
    Issue.record("Expected inline source")
    return
  }

  #expect(source.utf8.elementsEqual("  -- e\u{301}\r\nreturn \"$literal\"\n".utf8))
  #expect(script.meta.id == "step" && !script.meta.isEnabled && script.meta.variableName == "out")
  #expect(script.meta.delay == 125 && script.meta.notification == .capsule)
  for invalid in [
    json.replacingOccurrences(of: "inline", with: "path"),
    json.replacingOccurrences(of: #""meta":"#, with: #""future":true,"meta":"#),
    json.replacingOccurrences(of: kind, with: #"{"appleScript":{"variant":{"jxa":{}}}}"#),
  ] {
    #expect(try V3AppleScript.inline(Data(invalid.utf8)) == nil)
  }
}
