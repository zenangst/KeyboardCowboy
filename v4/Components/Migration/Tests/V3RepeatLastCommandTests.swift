import Migration
import Testing

@Test func `repeat last requires exactly one empty action and representable metadata`() throws {
  let meta: [String: Any] = ["id": "r", "name": "Repeat", "enabled": false]
  let action: [String: Any] = ["repeatLastWorkflow": [String: Any]()]
  var fields: [String: Any] = ["kind": action, "meta": meta]
  let result = try #require(try V3RepeatLastCommand.convert(fields))
  #expect(result.id == "r" && result.name == "Repeat" && !result.isEnabled)
  fields["kind"] = ["repeatLastWorkflow": ["future": true]]
  #expect(try V3RepeatLastCommand.convert(fields) == nil)
  fields["kind"] = ["userMode": [:]]
  #expect(try V3RepeatLastCommand.convert(fields) == nil)
  fields["kind"] = action
  fields["meta"] = meta.merging(["future": true]) { _, new in new }
  #expect(try V3RepeatLastCommand.convert(fields) == nil)
}
