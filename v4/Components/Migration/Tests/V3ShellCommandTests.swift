import Foundation
import Migration
import Testing

@Test func `JXA output requires one unambiguous named reference`() throws {
  let json = #"""
  {"scriptCommand":{"kind":{"appleScript":{"variant":{"jxa":{}}}},"source":{"inline":{"_0":"e\u0301 '$result'\r\n"}},
  "meta":{"id":"s","name":"Consumer","enabled":true}}}
  """#
  let script = try #require(try V3AppleScript.outputJXA(Data(json.utf8), variable: "result"))
  guard case let .inline(source) = script.source else {
    Issue.record("Expected inline source")
    return
  }

  #expect(source.utf8.elementsEqual("e\u{301} '$result'\r\n".utf8))
  for name in ["result_SUFFIX", "result $result", "result $LAST_KEY", "SELECTED_TEXT", "PASTEBOARD_SUFFIX"] {
    let data = Data(json.replacingOccurrences(of: "result", with: name).utf8)
    let variable = name.hasPrefix("result") ? "result" : name
    #expect(try V3AppleScript.outputJXA(data, variable: variable) == nil)
  }
}

@Test func `last key templates require an explicitly disabled inline script`() throws {
  let json = #"""
  {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"echo $LAST_KEY\r\n"}},
  "meta":{"id":"s","name":"Event","enabled":false,"notification":"bezel"}}}
  """#
  let data = Data(json.utf8)
  #expect(try V3ShellCommand.convert(data) == nil)
  let script = try #require(try V3ShellCommand.disabledLastKeyTemplate(data))
  #expect(script.shellExecution == .lastKeyTemplate && script.source == .inline("echo $LAST_KEY\r\n"))
  #expect(!script.meta.isEnabled && script.meta.notification != nil)
  for (from, to) in [("false", "true"), ("inline", "path"), ("LAST_KEY", "LAST_KEY_CODE"),
                     ("LAST_KEY", "LAST_KEY $LAST_KEY_CODE"), ("LAST_KEY", "SELECTED_TEXT"),
                     ("notification", "unknown")] {
    let invalid = Data(json.replacingOccurrences(of: from, with: to).utf8)
    #expect(try V3ShellCommand.disabledLastKeyTemplate(invalid) == nil)
  }
}

@Test func `selection substitution is disabled-only and never a literal shell`() throws {
  let json = #"""
  {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"printf '$SELECTED_TEXT'\r\n"}},
  "meta":{"id":"s","name":"Selection","enabled":false,"delay":12,"variableName":"output"}}}
  """#
  let data = Data(json.utf8)
  #expect(try V3ShellCommand.convert(data) == nil)
  let script = try #require(try V3ShellCommand.disabledSelectionTemplate(data))
  #expect(script.shellExecution == .selectionTemplate && !script.meta.isEnabled)
  #expect(script.meta.delay == 12 && script.meta.variableName == "output")
  #expect(script.source == .inline("printf '$SELECTED_TEXT'\r\n"))
  for (from, to) in [("false", "true"), ("inline", "path"), ("SELECTED_TEXT", "PASTEBOARD"),
                     ("SELECTED_TEXT", "SELECTED_TEXT_SUFFIX"), ("SELECTED_TEXT", "SELECTED_TEXT $PASTEBOARD2"),
                     ("SELECTED_TEXT", "SELECTED_TEXT $SELECTED_TEXT_SUFFIX"),
                     ("SELECTED_TEXT", "SELECTED_TEXT $LAST_KEY"), ("\"delay\"", "\"unknown\"")] {
    let invalid = Data(json.replacingOccurrences(of: from, with: to).utf8)
    #expect(try V3ShellCommand.disabledSelectionTemplate(invalid) == nil)
    #expect(try V3ShellCommand.convert(invalid) == nil)
  }
}

@Test(arguments: [#""sh""#, #"{"shellScript":{}}"#])
func `shell transport preserves source bytes and rejects unsupported fields`(_ kind: String) throws {
  let source = #"  printf 'e\u0301'\r\n"#
  let json = #"""
  {"scriptCommand":{"kind":\#(kind),"source":{"inline":{"_0":"\#(source)"}},"meta":{
    "id":"cmd","name":"Shell","enabled":false,"variableName":"out"}}}
  """#
  let command = try #require(try V3ShellCommand.convert(Data(json.utf8)))
  guard case let .inline(text) = command.source else {
    Issue.record("Expected inline shell")
    return
  }

  #expect(text.utf8.elementsEqual("  printf 'e\u{301}'\r\n".utf8))
  #expect(!command.meta.isEnabled && command.meta.variableName == "out")
  for addition in [#""future":true,"#, #""shellExecution":"direct","#, #""inlineShellRevision":null,"#] {
    let extra = json.replacingOccurrences(of: #""kind":"#, with: addition + #""kind":"#)
    #expect(try V3ShellCommand.convert(Data(extra.utf8)) == nil)
  }
}
