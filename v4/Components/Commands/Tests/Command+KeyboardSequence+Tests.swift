import Commands
import Testing

@Test func `fixed keyboard sequence rejects unsupported keys and oversized lists`() {
  #expect(Command.KeyboardSequence(keys: [.init(keyCode: 0, modifiers: [.control])]).isValid)
  #expect(!Command.KeyboardSequence(keys: []).isValid)
  #expect(!Command.KeyboardSequence(keys: .init(repeating: .init(keyCode: 0), count: 33)).isValid)
  #expect(!Command.KeyboardSequence(keys: [.init(keyCode: 128)]).isValid)
  #expect(!Command.KeyboardSequence(keys: [.init(keyCode: 59)]).isValid)
  #expect(!Command.KeyboardSequence(keys: [.init(keyCode: 0, modifiers: [.control, .control])]).isValid)
}
