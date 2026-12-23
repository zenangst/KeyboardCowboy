import Commands
import Foundation
import Migration
import Testing

@Test
func `inline JXA preserves exact source and metadata`() throws {
  let json = #"""
  {"scriptCommand":{"kind":{"appleScript":{"variant":{"jxa":{}}}},
  "source":{"inline":{"_0":"  const value = \"literal\";\r\nvalue;\n"}},
  "meta":{"id":"step","name":"Script","enabled":false,"delay":125,"variableName":"out"}}}
  """#
  let script = try #require(try V3AppleScript.inline(Data(json.utf8), variant: .jxa))
  guard case let .inline(source) = script.source else {
    Issue.record("Expected inline source")
    return
  }

  #expect(source.utf8.elementsEqual("  const value = \"literal\";\r\nvalue;\n".utf8))
  #expect(script.kind == .appleScript(variant: .jxa))
  #expect(script.meta.id == "step" && !script.meta.isEnabled)
  #expect(script.meta.delay == 125 && script.meta.variableName == "out")
  for (old, new) in [
    ("jxa", "regular"), ("inline", "path"), ("step", ""), ("literal", "$previous"),
    (#""delay":125"#, #""unknown":125"#),
  ] {
    let changed = json.replacingOccurrences(of: old, with: new)
    #expect(try V3AppleScript.inline(Data(changed.utf8), variant: .jxa) == nil)
  }
}
