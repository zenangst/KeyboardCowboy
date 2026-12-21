import Carbon
import Commands
import CoreGraphics
import Foundation
@testable import HostInput
import IOKit.hidsystem
import KeyCodeSystem
import MachPortSystem
import Testing

private let keys: [Command.KeyboardSequence.Key] = [.init(keyCode: 0), .init(keyCode: 11), .init(keyCode: 8)]

@MainActor
@Test func `fixed keyboard sequence submits each pair in order`() async throws {
  var pairs: [UInt16] = []
  var sleeps = 0
  let submitted = try await HostInput.postSequence(keys, sleep: { sleeps += 1 }, stillFocused: { true }, postPair: {
    pairs.append($0.keyCode)
  })
  #expect(submitted)
  #expect(pairs == [0, 11, 8])
  #expect(sleeps == 2)
}

@MainActor
@Test func `native physical playback does not need a layout`() async throws {
  let sequence = Command.KeyboardSequence(keys: [.init(keyCode: UInt16(kVK_ANSI_Keypad1), modifiers: [.shift])])
  var submitted: [CGEventFlags] = []
  let played = try await HostInput.playKeyboardSequence(
    sequence, lookup: { _ in Issue.record("Physical keys do not use label lookup"); return nil },
    layoutIsCurrent: { false }, stillFocused: { true },
    postPair: { code, flags in
      #expect(code == UInt16(kVK_ANSI_Keypad1))
      submitted.append(flags)
    },
  )
  #expect(played)
  #expect(submitted == [[.maskShift, .maskNumericPad]])
}

@MainActor
@Test func `fixed keyboard sequence stops when the target changes`() async {
  var pairs: [UInt16] = []
  await #expect(throws: HostInput.SequenceFailure.focusChanged) {
    _ = try await HostInput.postSequence(keys, sleep: {}, stillFocused: { pairs.isEmpty }, postPair: {
      pairs.append($0.keyCode)
    })
  }
  #expect(pairs == [0])
}

@MainActor
@Test(arguments: ["system-wide", "original app", "PID reused", "app changed", "no original app", "posting blocked"])
func `generated key pair uses one validated destination for both edges`(scenario: String) throws {
  let launch = Date(timeIntervalSince1970: 42)
  let original = HostInput.KeyboardProcess(pid: 3, launchDate: launch)
  let frontmost: HostInput.KeyboardProcess = switch scenario {
  case "PID reused": .init(pid: 3, launchDate: launch + 1)
  case "system-wide", "app changed": .init(pid: 4, launchDate: launch)
  default: original
  }
  let systemWide = scenario == "system-wide"
  var destinations: [HostInput.KeyboardDestination] = []
  var edges: [CGEventType] = []
  let poster = MachPortSystem.KeyboardEventPoster(eventSource: nil, syntheticSignature: 42)
  func submit() throws {
    try HostInput.submitKeyboardPair(
      0, [], delivery: systemWide ? .systemWide : .originalApp,
      original: scenario == "no original app" ? nil : original,
      using: poster, canPost: { scenario != "posting blocked" }, frontmost: { frontmost },
      post: { event, destination in
        edges.append(event.type)
        destinations.append(destination)
      },
    )
  }
  if systemWide || scenario == "original app" {
    try submit()
    #expect(edges == [.keyDown, .keyUp])
    #expect(destinations == Array(repeating: systemWide ? .systemWide : .process(original.pid), count: 2))
  } else {
    let error: HostInput.SequenceFailure = scenario == "posting blocked" ? .postingUnavailable : .focusChanged
    #expect(throws: error) {
      try submit()
    }
    #expect(edges.isEmpty)
  }
}

@MainActor
@Test func `fixed keyboard sequence does not post without an initial target`() async throws {
  let submitted = try await HostInput.postSequence(keys, sleep: {}, stillFocused: { false }, postPair: { _ in
    Issue.record("No key pairs should be posted")
  })
  #expect(!submitted)
}

@MainActor
@Test func `native layout playback keeps sided flags and iteration order`() async throws {
  typealias Layout = KeyCodeSystem.Layout
  let us = try Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let french = try Layout(inputSourceID: "com.apple.keylayout.French").legacyShortcutLookup()
  #expect(us.keyCode(for: "a") == kVK_ANSI_A)
  #expect(us.keyCode(for: "A") == nil)
  #expect(french.keyCode(for: "a") == kVK_ANSI_Q)
  #expect(us.keyCode(for: "#1") == nil)
  #expect(us.keyCode(for: "#1", expectedFixedCode: UInt16(kVK_ANSI_Keypad1)) == kVK_ANSI_Keypad1)

  let playback = Command.KeyboardSequence.LayoutPlayback(
    keys: [.init(label: "a", modifiers: [.command, .option, .control, .shift]), .init(label: "↩")], iterations: 2,
  )
  var codes: [UInt16] = []
  var eventFlags: [CGEventFlags] = []
  let submitted = try await HostInput.playKeyboardSequence(
    .init(layoutPlayback: playback, meta: .init()), lookup: { french.keyCode(
      for: $0.label,
      expectedFixedCode: $0.expectedKeyCode,
    ) },
    layoutIsCurrent: { true }, stillFocused: { true },
    postPair: {
      codes.append($0)
      eventFlags.append($1)
    },
  )
  let flags: CGEventFlags = [
    .maskNonCoalesced, .maskCommand, .maskAlternate, .maskControl, .maskShift,
    .init(rawValue: UInt64(
      NX_DEVICELCMDKEYMASK | NX_DEVICELALTKEYMASK | NX_DEVICELCTLKEYMASK |
        NX_DEVICELSHIFTKEYMASK,
    )),
  ]
  #expect(submitted)
  #expect(codes.map(Int.init) == [kVK_ANSI_Q, kVK_Return, kVK_ANSI_Q, kVK_Return])
  #expect(eventFlags == [flags, .maskNonCoalesced, flags, .maskNonCoalesced])
}

@MainActor
@Test func `native layout playback produces matched tagged events with exact special flags`() async throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let playback = Command.KeyboardSequence.LayoutPlayback(keys: [
    .init(label: "a", modifiers: [.rightCommand, .rightOption, .rightControl, .rightShift, .function, .capsLock]),
    .init(label: "↑", modifiers: [.command, .rightCommand]),
    .init(label: "F1"),
    .init(label: "f1"),
  ], iterations: 1)
  let poster = MachPortSystem.KeyboardEventPoster(eventSource: nil, syntheticSignature: 42)
  var events: [CGEvent] = []
  let submitted = try await HostInput.playKeyboardSequence(
    .init(layoutPlayback: playback, meta: .init()), lookup: { layout.keyCode(
      for: $0.label,
      expectedFixedCode: $0.expectedKeyCode,
    ) },
    layoutIsCurrent: { true }, stillFocused: { true },
    postPair: { code, flags in
      try events.append(poster.createEvent(keyCode: code, action: .down, flags: flags))
      try events.append(poster.createEvent(keyCode: code, action: .up, flags: flags))
    },
  )

  let codes = [kVK_ANSI_A, kVK_UpArrow, kVK_F1, kVK_F1].flatMap { [Int64($0), Int64($0)] }
  let flags = expectedSpecialFlags
  #expect(submitted)
  #expect(events.map(\.type) == Array(repeating: [CGEventType.keyDown, .keyUp], count: 4).flatMap(\.self))
  #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == codes)
  #expect(events.map(\.flags) == flags.flatMap { [$0, $0] })
  #expect(events.allSatisfy {
    $0.getIntegerValueField(.eventSourceUserData) == 42 && $0.getIntegerValueField(.keyboardEventAutorepeat) == 0
  })
}

@MainActor
@Test func `native layout playback preflights every key before posting`() async {
  let playback = Command.KeyboardSequence.LayoutPlayback(keys: [.init(label: "a"), .init(label: "b")], iterations: 1)
  await #expect(throws: HostInput.SequenceFailure.unresolvedKey("b")) {
    try await HostInput.playKeyboardSequence(
      .init(layoutPlayback: playback, meta: .init()), lookup: { $0.label == "a" ? kVK_ANSI_A : nil },
      layoutIsCurrent: { true }, stillFocused: { true },
      postPair: { _, _ in Issue.record("An unresolved sequence must not post even its first pair") },
    )
  }
}

@MainActor
@Test(arguments: [true, false])
func `native layout playback stops when focus or layout changes`(changeLayout: Bool) async {
  let playback = Command.KeyboardSequence.LayoutPlayback(keys: [.init(label: "a")], iterations: 2)
  var codes: [UInt16] = []
  let error: HostInput.SequenceFailure = changeLayout ? .layoutChanged : .focusChanged
  await #expect(throws: error) {
    try await HostInput.playKeyboardSequence(
      .init(layoutPlayback: playback, meta: .init()), lookup: { _ in kVK_ANSI_A },
      layoutIsCurrent: { !changeLayout || codes.isEmpty },
      stillFocused: { changeLayout || codes.isEmpty },
      postPair: { code, _ in codes.append(code) },
    )
  }
  #expect(codes == [UInt16(kVK_ANSI_A)])
}

@MainActor
@Test func `native layout playback checks cancellation again after verifying focus`() async {
  let sequence = Command.KeyboardSequence.LayoutPlayback(keys: [.init(label: "a")], iterations: 1)
  let playback = Task {
    try await HostInput.playKeyboardSequence(
      .init(layoutPlayback: sequence, meta: .init()),
      lookup: { _ in kVK_ANSI_A },
      layoutIsCurrent: { true },
      stillFocused: {
        withUnsafeCurrentTask { $0?.cancel() }
        return true
      },
      postPair: { _, _ in Issue.record("A cancelled sequence must not post") },
    )
  }
  await #expect(throws: CancellationError.self) { try await playback.value }
}

private let expectedSpecialFlags: [CGEventFlags] = [
  [
    .maskNonCoalesced,
    .maskSecondaryFn,
    .maskAlphaShift,
    .maskCommand,
    .maskAlternate,
    .maskControl,
    .maskShift,
    .init(rawValue: UInt64(
      NX_DEVICERCMDKEYMASK | NX_DEVICERALTKEYMASK | NX_DEVICERCTLKEYMASK |
        NX_DEVICERSHIFTKEYMASK,
    )),
  ],
  [
    .maskNonCoalesced,
    .maskNumericPad,
    .maskCommand,
    .init(rawValue: UInt64(NX_DEVICELCMDKEYMASK | NX_DEVICERCMDKEYMASK)),
  ],
  [.maskNonCoalesced, .maskSecondaryFn, .init(rawValue: UInt64(NX_DEVICELCMDKEYMASK))],
  .maskNonCoalesced,
]
