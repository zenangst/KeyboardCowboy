import Commands
import Foundation
import Testing

@Test func `only identified playback keys can omit their modifier list`() throws {
  typealias Key = Command.KeyboardSequence.LayoutPlayback.Key
  let decoder = JSONDecoder()
  for invalid in [#"{"label":"a"}"#, #"{"label":"a","shortcutID":"one","modifiers":null}"#] {
    #expect(throws: DecodingError.self) { try decoder.decode(Key.self, from: Data(invalid.utf8)) }
  }
  let original = Data(#"{"label":"a","modifiers":[]}"#.utf8)
  let key = try decoder.decode(Key.self, from: original)
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  #expect(try encoder.encode(key) == original)
}

@Test func `fixed keyboard sequence rejects unsupported keys and oversized lists`() {
  #expect(Command.KeyboardSequence(keys: [.init(keyCode: 0, modifiers: [.control])]).isValid)
  #expect(!Command.KeyboardSequence(keys: []).isValid)
  #expect(!Command.KeyboardSequence(keys: .init(repeating: .init(keyCode: 0), count: 33)).isValid)
  #expect(!Command.KeyboardSequence(keys: [.init(keyCode: 128)]).isValid)
  #expect(!Command.KeyboardSequence(keys: [.init(keyCode: 59)]).isValid)
  #expect(!Command.KeyboardSequence(keys: [.init(keyCode: 0, modifiers: [.control, .control])]).isValid)
}
