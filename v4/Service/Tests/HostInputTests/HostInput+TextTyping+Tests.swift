import Carbon
import Commands
import Foundation
@testable import HostInput
import KeyCodeSystem
import Testing
import TextFeature

@MainActor
@Test(arguments: [false, true])
func `lost field or uncertain write never falls back to paste`(writeAttempted: Bool) async {
  enum Failure: Error { case unconfirmed }
  var writes = 0
  do {
    try await HostInput.insertInstantly(attempt: {
      guard writeAttempted else { throw HostInput.GuardedTextFailure.focusChanged }

      writes += 1
      throw Failure.unconfirmed
    }, paste: { Issue.record("Unexpected paste") })
    Issue.record("Expected insertion to stop")
  } catch {
    #expect(writeAttempted ? error is Failure : error as? HostInput.GuardedTextFailure == .focusChanged)
  }
  #expect(writes == (writeAttempted ? 1 : 0))
}

@MainActor
@Test(arguments: ["\r", "\n", "\r\n", "\u{85}", "\u{2028}", "\u{2029}"])
func `keyboard text rejects every newline that typing records as Return before any output`(
  _ separator: String,
) async throws {
  var edges: [TextTyping.KeyEvent] = []
  let typing = TextTyping(lookup: { _, _, _ in nil }, post: { code, event, _ in
    #expect(code == kVK_Return)
    edges.append(event)
  })
  let input = "before" + separator + "after"
  try await typing.run(.init(input: input, mode: .typing))
  #expect(edges == [.down, .up])
  #expect(!Command.Text.Insertion(input: input, mode: .typing).permitsKeyboardInsertion)
}

@Test(arguments: Command.Text.Insertion.Mode.allCases)
func `insertion alone never authorizes a saved Enter action`(_ mode: Command.Text.Insertion.Mode) {
  #expect(Command.Text.Insertion(input: "sample", mode: mode).permitsKeyboardInsertion)
  #expect(!Command.Text.Insertion(input: "sample", mode: mode, actions: [.insertEnter]).permitsKeyboardInsertion)
}

@MainActor
@Test func `host typing keeps return labels literal`() async throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US")
  let layouts = HostInput.KeyboardLayoutSession(center: NotificationCenter()) { layout }
  var literal = ""
  let typing = HostInput.textTyping(layouts: layouts, post: { _, _, _ in
    Issue.record("Literal glyphs must not post a key")
  }, postUnmapped: { literal += $0 })
  try await typing(.init(input: "↩⌅", mode: .typing))
  #expect(literal == "↩⌅")
}

@MainActor
@Test func `host typing avoids option bindings for nordic letters on US layout`() async throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US")
  let layouts = HostInput.KeyboardLayoutSession(center: NotificationCenter()) { layout }
  var trace: [String] = []
  let typing = HostInput.textTyping(layouts: layouts, post: { code, event, modifiers in
    trace.append("\(code):\(event == .down ? "down" : "up"):\(modifiers.rawValue)")
  }, postUnmapped: {
    trace.append($0)
  })
  try await typing(.init(input: "AåæøäöÅÆØÄÖ", mode: .typing))

  let shift = TextTyping.Modifiers.shift.rawValue
  let expected = ["\(kVK_ANSI_A):down:\(shift)", "\(kVK_ANSI_A):up:\(shift)"] + "åæøäöÅÆØÄÖ".map(String.init)
  #expect(trace == expected)
}

@MainActor
@Test(arguments: [
  ("Norwegian", "åæø ÅÆØ"),
  ("Swedish", "åäö ÅÄÖ"),
  ("Swedish-Pro", "åäö ÅÄÖ"),
])
func `host typing resolves nordic letters without dead key sequences`(layoutName: String, sample: String) async throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.\(layoutName)")
  let layouts = HostInput.KeyboardLayoutSession(center: NotificationCenter()) { layout }
  var events: [TypedEvent] = []
  let typing = HostInput.textTyping(layouts: layouts) { code, action, modifiers in
    events.append(TypedEvent(code: code, action: action, modifiers: modifiers))
  }
  try await typing(.init(input: sample, mode: .typing))

  let letters = [kVK_ANSI_LeftBracket, kVK_ANSI_Quote, kVK_ANSI_Semicolon]
  let codes = letters + [kVK_Space] + letters
  #expect(events.map(\.code) == codes.flatMap { [$0, $0] })
  #expect(events.map(\.action) == codes.flatMap { _ in [TextTyping.KeyEvent.down, .up] })
  #expect(events.map(\.modifiers) == Array(repeating: [], count: 8) + Array(repeating: .shift, count: 6))
}

@MainActor
@Test func `host typing uses one layout per command and picks up refresh on the next command`() async throws {
  let us = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US")
  let french = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.French")
  let center = NotificationCenter()
  var next = us
  var loads = 0
  let layouts = HostInput.KeyboardLayoutSession(center: center) {
    loads += 1
    return next
  }
  var events: [TypedEvent] = []
  let typing = HostInput.textTyping(layouts: layouts) { code, action, modifiers in
    events.append(TypedEvent(code: code, action: action, modifiers: modifiers))
    if events.count == 1 {
      next = french
      center.post(name: HostInput.KeyboardLayoutSession.sourceChanged, object: nil)
    }
  }
  try await typing(.init(input: "aa", mode: .typing))
  try await typing(.init(input: "Aé ", mode: .typing))

  let codes = [kVK_ANSI_A, kVK_ANSI_A, kVK_ANSI_Q, kVK_ANSI_2, kVK_Space]
  #expect(events.map(\.code) == codes.flatMap { [$0, $0] })
  #expect(events.map(\.action) == codes.flatMap { _ in [TextTyping.KeyEvent.down, .up] })
  #expect(events.map(\.modifiers) == [[], [], [], [], .shift, .shift, [], [], [], []])
  #expect(loads == 2)
}

@MainActor
@Test func `host typing does not post without A layout`() async throws {
  let layouts = HostInput.KeyboardLayoutSession(center: NotificationCenter()) {
    throw KeyCodeSystem.LookupError.layoutUnavailable
  }
  let typing = HostInput.textTyping(layouts: layouts) { _, _, _ in
    Issue.record("Unexpected post")
  }
  try await typing(.init(input: "", mode: .typing))
  await #expect(throws: KeyCodeSystem.LookupError.layoutUnavailable) {
    try await typing(.init(input: "a", mode: .typing, actions: [.insertEnter]))
  }
  try await HostInput.textTyping(using: nil, layouts: layouts)(.init(input: "a", mode: .typing))
}

private struct TypedEvent {
  let code: Int
  let action: TextTyping.KeyEvent
  let modifiers: TextTyping.Modifiers
}
