import Migration
import Testing

@Test func `system metadata is exact and unknown fields are not dropped`() throws {
  let meta: [String: Any] = ["id": "sys", "name": "System", "enabled": false, "delay": 5, "variableName": "out"]
  var fields: [String: Any] = ["kind": "missionControl", "meta": meta]
  let command = try #require(try V3SystemCommand.convert(fields))
  #expect(command.kind == "missionControl" && !command.meta.isEnabled)
  #expect(command.meta.delay == 5 && command.meta.variableName == "out")
  fields["meta"] = meta.merging(["extra": true]) { _, new in new }
  #expect(try V3SystemCommand.convert(fields) == nil)
  fields["meta"] = meta
  fields["extra"] = true
  #expect(try V3SystemCommand.convert(fields) == nil)
}
