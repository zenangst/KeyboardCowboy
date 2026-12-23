import Commands
import Migration
import Testing

@Test func `Text defaults preserve bytes and duplicate submissions are not silently collapsed`() throws {
  let input = " Cafe\u{301}\r\n$SELECTED_TEXT $output\t"
  var values: [String: Any] = ["input": input, "meta": ["id": "text", "name": "Text", "enabled": true]]
  func convert() throws -> Command.Text? {
    try V3TextCommand.convert(["kind": ["insertText": ["_0": values]]])
  }
  guard case let .insertText(text) = try convert()?.kind else {
    Issue.record("Expected an insertion")
    return
  }

  #expect(text.input.utf8.elementsEqual(input.utf8))
  #expect(text.mode == .instant && text.actions.isEmpty)
  values["actions"] = ["insertEnter", "insertEnter"]
  #expect(try convert() == nil)
  values["actions"] = ["insertEnter"]
  values["future"] = true
  #expect(try convert() == nil)
}
