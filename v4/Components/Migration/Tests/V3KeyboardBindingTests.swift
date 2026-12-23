import Foundation
import KeyboardTriggers
import Migration
import Testing

@Test func `summary uses standalone chords only when the trigger omits them`() throws {
  let field = Data(#"[{"key":"x","modifiers":["r@"]}]"#.utf8)
  let unrelated = Data(#"{"snippet":{}}"#.utf8)
  let null = Data(#"{"keyboardShortcuts":null}"#.utf8)
  let wrapped = Data(#"{"keyboardShortcuts":{"shortcuts":[{"key":"y","modifiers":null}]}}"#.utf8)
  let invalid = Data(#"{"keyboardShortcuts":[{"key":"z","modifiers":["unknown"]}]}"#.utf8)
  #expect(try V3KeyboardBinding.summary(trigger: unrelated, field: field)?.first?.modifiers == [.rightCommand])
  #expect(try V3KeyboardBinding.summary(trigger: null, field: field) == nil)
  #expect(try V3KeyboardBinding.summary(trigger: wrapped, field: invalid)?.map(\.key) == ["y"])
  #expect(throws: DecodingError.self) { try V3KeyboardBinding.summary(trigger: invalid, field: field) }
}

@Test func `slot inspection accepts historical arrays without widening web review`() throws {
  let list = #"[{"key":"x"},{"key":"y"}]"#
  let array = Data(#"{"keyboardShortcuts":\#(list)}"#.utf8)
  let wrapped = Data(#"{"keyboardShortcuts":{"shortcuts":\#(list)}}"#.utf8)
  let null = Data(#"{"keyboardShortcuts":null}"#.utf8)
  #expect(try V3KeyboardBinding.preview(Data(list.utf8), as: .slotField)?.map(\.key) == ["x", "y"])
  #expect(try V3KeyboardBinding.preview(array, as: .slotTrigger)?.map(\.key) == ["x", "y"])
  #expect(try V3KeyboardBinding.preview(null, as: .slotTrigger) == nil)
  for shape in [V3KeyboardBinding.Preview.slotTrigger, .webTrigger] {
    #expect(try V3KeyboardBinding.preview(wrapped, as: shape)?.map(\.key) == ["x", "y"])
    #expect(try V3KeyboardBinding.preview(Data("{}".utf8), as: shape) == nil)
  }
  for invalid in [array, null, Data("[]".utf8)] {
    #expect(throws: DecodingError.self) { try V3KeyboardBinding.preview(invalid, as: .webTrigger) }
  }
}

@Test func `claim options distinguish absent explicit and malformed values`() throws {
  let native = KeyboardTriggers.ClaimOptions(.init(
    shortcuts: [.init(key: "x")], allowRepeat: false, keepLastPartialMatch: false,
    leaderKey: false, passthrough: false, holdDuration: 0,
  ))
  #expect(native.present == [.allowRepeat, .keepLastPartialMatch, .leaderKey, .passthrough, .holdDuration])
  #expect(native.allowRepeat == false && native.holdDuration == 0)
  #expect(KeyboardTriggers.ClaimOptions(.init(shortcuts: [])).present.isEmpty)
  let source = #"""
  {"keyboardShortcuts":{"shortcuts":[{"key":"x","modifiers":[]}],"allowRepeat":0,
  "keepLastPartialMatch":null,"passthrough":1,"extra":true}}
  """#
  let claim = try #require(try V3KeyboardBinding.claim(Data(source.utf8)))
  let options = try #require(claim.options)
  #expect(!claim.omitsModifiers && claim.knownChords && claim.keyboardOnly)
  #expect(!options.validRepeat && !options.validPartialMatch && options.passthrough == nil)
  #expect(options.present == [.allowRepeat, .keepLastPartialMatch, .passthrough, .unknown])
  let array = try #require(try V3KeyboardBinding.claim(Data(#"{"keyboardShortcuts":[{"key":"x"}]}"#.utf8)))
  #expect(array.options == nil && array.omitsModifiers)
  let boolean = Data(#"{"keyboardShortcuts":{"holdDuration":true}}"#.utf8)
  let seconds = Data(#"{"keyboardShortcuts":{"holdDuration":0.4}}"#.utf8)
  #expect(V3KeyboardBinding.holdDuration(boolean) == nil)
  #expect(V3KeyboardBinding.holdDuration(seconds) == 0.4)
}

@Test func `keyboard binding preserves optional fields`() throws {
  let source = #"{"keyboardShortcuts":{"shortcuts":[{"key":"a","id":"x"}]}}"#
  let converted = try V3KeyboardBinding.convert(Data(source.utf8))
  let binding = try #require(converted)
  #expect(binding.shortcuts == [.init(key: "a", id: "x")])
  #expect(binding.shortcuts[0].modifiers == nil)
  #expect(binding.savedShortcuts.map(\.key) == ["a"])
  #expect(binding.savedShortcuts.map(\.modifiers) == [[]])
  #expect(binding.allowRepeat == nil)
}

@Test func `keyboard binding rejects lossy shapes`() throws {
  for source in [
    #"{"keyboardShortcuts":{"shortcuts":[{"key":"a","extra":true}]}}"#,
    #"{"keyboardShortcuts":{"shortcuts":[{"key":""}]}}"#,
    #"{"keyboardShortcuts":{"shortcuts":[]}}"#,
    #"{"keyboardShortcuts":{"shortcuts":[{"key":"a","modifiers":null}]}}"#,
    #"{"keyboardShortcuts":{"shortcuts":[{"key":"a"}],"allowRepeat":1}}"#,
    #"{"keyboardShortcuts":{"shortcuts":[{"key":"a"}],"unknown":true}}"#,
    #"{"keyboardShortcuts":{"shortcuts":[{"key":"a"}]},"other":true}"#,
    #"{"keyboardShortcuts":[{"key":"a"}]}"#,
  ] {
    #expect(throws: (any Error).self) { try V3KeyboardBinding.convert(Data(source.utf8)) }
  }
  #expect(try V3KeyboardBinding.convert(Data(#"{"other":true}"#.utf8)) == nil)
}
