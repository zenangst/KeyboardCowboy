import CoreGraphics
@testable import HostInput
import Testing

@MainActor
@Test func `text posting maps events and modifiers`() throws {
  struct Event {
    let code: CGKeyCode
    let down: Bool
    let flags: CGEventFlags
  }
  var trace: [Event] = []
  let post = HostInput.textPosting { code, action, flags in
    trace.append(Event(code: code, down: action == .down, flags: flags))
  }
  try post(9, .down, [.command, .option, .shift])
  try post(9, .up, [])
  #expect(trace.map(\.code) == [9, 9])
  #expect(trace.map(\.down) == [true, false])
  #expect(trace.map(\.flags) == [[.maskCommand, .maskAlternate, .maskShift], []])
}

@MainActor
@Test func `text posting preserves missing poster no op and rejects invalid codes`() throws {
  try HostInput.textPosting(using: nil)(-1, .down, .command)
  let post = HostInput.textPosting { _, _, _ in Issue.record("Unexpected post") }
  #expect(throws: HostInput.PostingError.invalidKeyCode(-1)) { try post(-1, .down, []) }
}
