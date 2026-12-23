import Migration
import Testing

@Test func `command hints retain display precedence without requiring complete commands`() {
  let system = #"{"systemCommand":{"kind":"hideAllApps"},"builtInCommand":{"kind":{"windowSwitcher":{}}}}"#
  #expect(V3CommandHint.classify(system) == .hideAllApps)
  func hint(_ kind: String) -> V3CommandHint? {
    V3CommandHint.classify(#"{"builtInCommand":{"kind":{\#(kind)}}}"#)
  }
  #expect(hint(#""windowSwitcher":null,"commandLine":{}"#) == .windowSwitcher)
  #expect(hint(#""commandLine":false,"userMode":{}"#) == .commandLine)
  #expect(hint(#""userMode":{},"macro":{"action":{"kind":{"record":{}}}}"#) == .userMode)
  #expect(hint(#""macro":{"action":{"kind":{"remove":{},"record":{}}}}"#) == .recordMacro)
  #expect(hint(#""macro":{"action":{"kind":{"future":{}}}}"#) == nil)
  #expect(V3CommandHint.classify("[]") == nil)
}
