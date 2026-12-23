import Foundation
import Migration
import Testing

@Test func `retained matches preserve schema one identity without relaxing native conversion`() throws {
  let source = #"""
  {"uiElementCommand":{"meta":{"id":"row","enabled":false,"name":"","notification":null},"predicates":[
  {"id":"p","kind":"*","compare":{"equals":{}},"properties":["identifier"],"value":" e\u0301 "}]}}
  """#
  let bytes = Data(source.utf8)
  let projected = try #require(try V3UIElementCommand.retainedMatch(bytes))
  #expect(projected.predicateID == nil && projected.role == .wildcard && !projected.meta.isEnabled)
  #expect(projected.value.utf8.elementsEqual(" e\u{301} ".utf8))
  #expect(try V3UIElementCommand.exactMatch(bytes) == nil)
  let capsule = Data(source.replacingOccurrences(of: "null", with: #""capsule""#).utf8)
  #expect(try V3UIElementCommand.retainedMatch(capsule)?.meta.notification == .capsule)
  #expect(try V3UIElementCommand.exactMatch(capsule)?.predicateID == "p")
  for (key, replacement) in [
    ("null", #""unknown""#), ("null", "false"), ("notification", "future"),
    (#""p""#, #""p","future":1"#), ("equals", "hasSuffix"), ("identifier", "value"),
  ] {
    let invalid = Data(source.replacingOccurrences(of: key, with: replacement).utf8)
    #expect(try V3UIElementCommand.retainedMatch(invalid) == nil)
  }
}

@Test func `keyboard alternatives retain order and cannot collapse to a single match`() throws {
  let source = #"""
  {"uiElementCommand":{"meta":{"id":"row","enabled":true,"name":"Press"},"predicates":[
  {"id":"a","kind":"*","compare":{"equals":{}},"properties":["title"],"value":" One "},
  {"id":"b","kind":"*","compare":{"equals":{}},"properties":["title"],"value":"Two"}]}}
  """#
  let bytes = Data(source.utf8)
  let result = try #require(try V3UIElementCommand.keyboardPredicate(bytes, commandID: "row"))
  #expect(result.match == .anyTitle([" One ", "Two"]))
  #expect(result.ids == ["a", "b"] && result.meta.id == "row")
  #expect(try V3UIElementCommand.keyboardPredicate(bytes, commandID: "other") == nil)
  #expect(try V3UIElementCommand.exactMatch(bytes) == nil)
  let duplicate = source.replacingOccurrences(of: #""b""#, with: #""a""#)
  #expect(try V3UIElementCommand.keyboardPredicate(Data(duplicate.utf8), commandID: "row") == nil)
}

@Test func `button conversion preserves exact predicate and rejects broad or lossy matches`() throws {
  let json = #"""
  {"uiElementCommand":{"predicates":[{"id":"match","kind":"button","compare":{"equals":{}},
  "properties":["description"],"value":"  e\u0301  "}],"meta":{"id":"row","enabled":true,"name":"Press"}}}
  """#
  let command = try #require(try V3UIElementCommand.exactMatch(Data(json.utf8)))
  #expect(command.predicateID == "match" && command.meta.id == "row")
  #expect(command.value.utf8.elementsEqual("  e\u{301}  ".utf8) && command.property == .description)
  let wildcard = json.replacingOccurrences(of: "button", with: "*")
  #expect(try V3UIElementCommand.exactMatch(Data(wildcard.utf8))?.role == .wildcard)
  let invalid = [("button", "unknown"), ("equals", "hasSuffix"), ("match", ""), ("\"match\"", "\"p\",\"x\":1")]
  for (key, replacement) in invalid {
    let changed = json.replacingOccurrences(of: key, with: replacement)
    #expect(try V3UIElementCommand.exactMatch(Data(changed.utf8)) == nil)
  }
}
