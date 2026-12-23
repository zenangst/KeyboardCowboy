import Foundation
import Migration
import Testing

@Test func `archived editing accepts sibling fields without granting replacement eligibility`() throws {
  let source = #"""
  {"other":{},"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a"}]}}},
  "meta":{"id":"step","name":"Key","enabled":true,"notification":null}}}
  """#
  #expect(try V3KeyboardCommand.archivedEditingSequence(source)?.meta.id == "step")
  #expect(try V3KeyboardCommand.archivedReplacement(from: Data(source.utf8), allowDelay: true) == nil)
  let unknown = source.replacingOccurrences(of: "null", with: #""future""#)
  #expect(try V3KeyboardCommand.archivedEditingSequence(unknown) == nil)
  #expect(try V3KeyboardCommand.archivedEditingSequence(#"{"keyboardCommand":null}"#) == nil)
  #expect(try V3KeyboardCommand.archivedEditingSequence("{}") == nil)
}

@Test func `single key replacements reject normalized repeats and preserve fixed and sided keys`() throws {
  let source = #"""
  {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"⌅"}]}}},
  "meta":{"id":"step","name":"Key","enabled":true,"delay":15}}}
  """#
  let bytes = Data(source.utf8)
  let fixed = try #require(try V3KeyboardCommand.archivedReplacement(from: bytes, allowDelay: true))
  #expect(fixed.sequence.layoutPlayback == nil && fixed.key.label == "⌅")
  #expect(fixed.sequence.keys.first?.keyCode == fixed.key.fixedKeyCode)
  #expect(fixed.sequence.meta.delay == 15 && fixed.sequence.meta.id == "step")
  #expect(try V3KeyboardCommand.archivedReplacement(from: bytes, allowDelay: false) == nil)
  let layout = source.replacingOccurrences(of: #""⌅""#, with: #""ö","modifiers":["r~","$"]"#)
  let result = try #require(try V3KeyboardCommand.archivedReplacement(from: Data(layout.utf8), allowDelay: true))
  #expect(result.key.label == "ö" && result.key.modifiers == [.rightOption, .shift])
  for (old, new) in [
    (#""iterations":1"#, #""iterations":0"#), (#""iterations":1"#, #""iterations":-1"#),
    (#""iterations":1"#, #""iterations":2"#), (#""iterations":1"#, #""iterations":true"#),
    (#""delay":15"#, #""notification":null"#), (#""delay":15"#, #""notification":"capsule""#),
    (#""delay":15"#, #""variableName":null"#), ("true", "false"), ("⌅", #"a"},{"key":"b"#),
  ] {
    let invalid = Data(source.replacingOccurrences(of: old, with: new).utf8)
    #expect((try? V3KeyboardCommand.archivedReplacement(from: invalid, allowDelay: true)) == nil)
  }
}

@Test func `archived playback checks raw notification counts and metadata before normalizing`() throws {
  let source = #"""
  {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a","modifiers":["r~"]}]}}},
  "meta":{"id":"step","name":"Key","enabled":true,"delay":15,"notification":"capsule"}}}
  """#
  let bytes = Data(source.utf8)
  let sequence = try #require(try V3KeyboardCommand.archivedPlayback(
    from: bytes, allowDelay: true, allowNotification: true,
  ))
  #expect(sequence.meta.notification == .capsule && sequence.meta.delay == 15)
  #expect(sequence.layoutPlayback?.keys.first?.modifiers == [.rightOption])
  #expect(try V3KeyboardCommand.archivedPlayback(from: bytes, allowDelay: false, allowNotification: true) == nil)
  #expect(try V3KeyboardCommand.archivedPlayback(from: bytes, allowDelay: true, allowNotification: false) == nil)
  for (key, value) in [
    (#""iterations":1"#, #""iterations":0"#), (#""iterations":1"#, #""iterations":2"#),
    ("true", "false"), ("capsule", "unknown"), (#""delay":15"#, #""variableName":null"#),
    (#""delay":15"#, #""extra":null"#),
  ] {
    let invalid = Data(source.replacingOccurrences(of: key, with: value).utf8)
    #expect(try V3KeyboardCommand.archivedPlayback(from: invalid, allowDelay: true, allowNotification: true) == nil)
  }
  let plain = source.replacingOccurrences(of: #""iterations":1"#, with: #""iterations":0"#)
    .replacingOccurrences(of: #""capsule""#, with: "null")
  let normalized = try V3KeyboardCommand.archivedPlayback(
    from: Data(plain.utf8), allowDelay: true, allowNotification: true,
  )
  #expect(normalized?.layoutPlayback?.iterations == 1 && normalized?.meta.notification == nil)
}

@Test func `Keyboard conversion retains layout labels ordered modifiers and disabled metadata`() throws {
  let key: [String: Any] = ["key": "ö", "modifiers": ["r~", "$"]]
  let command: [String: Any] = ["keyboardShortcuts": [key], "iterations": 3]
  let fields: [String: Any] = [
    "kind": ["key": ["command": command]],
    "meta": ["id": "step", "name": "Test", "enabled": false, "delay": 15],
  ]
  guard case let .keyboardSequence(sequence) = try V3KeyboardCommand.convert(fields) else {
    Issue.record("Expected native layout playback")
    return
  }

  let playback = try #require(sequence.layoutPlayback)
  #expect(playback.keys == [.init(label: "ö", modifiers: [.rightOption, .shift])])
  #expect(playback.iterations == 3)
  #expect(sequence.meta.id == "step" && !sequence.meta.isEnabled && sequence.meta.delay == 15)
}

@Test func `Input source conversion refuses unknown options instead of dropping them`() throws {
  let value = ["id": "source", "inputSourceId": "com.example.layout"]
  var fields: [String: Any] = [
    "kind": ["inputSource": ["command": value]],
    "meta": ["id": "step", "name": "Layout", "enabled": true],
  ]
  guard case let .inputSource(command) = try V3KeyboardCommand.convert(fields) else {
    Issue.record("Expected native input source")
    return
  }

  #expect(command.inputSourceID == "com.example.layout")
  #expect(command.meta.id == "step")
  fields["futureOption"] = true
  guard case .unsupported = try V3KeyboardCommand.convert(fields) else {
    Issue.record("Unknown options must prevent conversion")
    return
  }
}
