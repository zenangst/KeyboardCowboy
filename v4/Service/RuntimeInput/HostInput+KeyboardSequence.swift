import AccessibilitySystem
import AppKit
import Carbon
import Commands
import KeyboardFeature
import KeyCodeSystem
import MachPortSystem

@MainActor
public extension HostInput {
  /// Submit bounded key pairs to the original frontmost application only,
  /// validating its focused window before every pair.
  static func postKeyboardSequence(
    _ sequence: Command.KeyboardSequence, to application: NSRunningApplication?,
    using poster: MachPortSystem.KeyboardEventPoster,
  ) async throws -> Bool {
    guard sequence.isValid else { throw SequenceFailure.invalidSequence }
    guard let application, let launchDate = application.launchDate,
          application.processIdentifier != getpid() else { return false }

    let pid = application.processIdentifier
    let accessibility = AccessibilitySystem.Client()
    func targetIsFrontmost() -> Bool {
      let active = NSWorkspace.shared.frontmostApplication
      return active?.processIdentifier == pid && active?.launchDate == launchDate
    }
    func focusedWindowID() async throws -> CGWindowID? {
      try await accessibility.withApplication(processIdentifier: pid) { session in
        guard let window = try session.focusedWindow() else { return nil }

        return try session.windowIDCandidate(for: window)
      }
    }

    func canDeliver() throws -> Bool {
      guard CGPreflightPostEventAccess(), !IsSecureEventInputEnabled() else { throw SequenceFailure.postingUnavailable }

      return targetIsFrontmost()
    }
    guard try canDeliver(), let window = try await focusedWindowID(), window != 0 else { return false }

    func stillFocused() async throws -> Bool {
      try await verifyKeyboardTarget(window: window, canDeliver: canDeliver, focusedWindowID: focusedWindowID)
    }
    func postPair(_ code: UInt16, _ flags: CGEventFlags) throws {
      guard CGPreflightPostEventAccess(), !IsSecureEventInputEnabled() else { throw SequenceFailure.postingUnavailable }

      let down = try poster.createEvent(keyCode: code, action: .down, flags: flags)
      let up = try poster.createEvent(keyCode: code, action: .up, flags: flags)
      guard targetIsFrontmost() else { throw SequenceFailure.focusChanged }

      down.postToPid(pid)
      up.postToPid(pid)
    }
    if let legacy = sequence.legacy {
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      return try await postLegacySequence(
        legacy, lookup: { layout.keyCode(for: $0.label, expectedFixedCode: $0.expectedKeyCode) }, layoutIsCurrent: { layout.isCurrent },
        stillFocused: stillFocused, postPair: postPair,
      )
    }
    return try await postSequence(sequence.keys, stillFocused: stillFocused) { key in
      let flags = key.modifiers.reduce(into: CGEventFlags()) { flags, modifier in
        switch modifier {
        case .command: flags.insert(.maskCommand)
        case .control: flags.insert(.maskControl)
        case .option: flags.insert(.maskAlternate)
        case .shift: flags.insert(.maskShift)
        }
      }
      try postPair(key.keyCode, KeyCodeSystem.keypad.contains(Int(key.keyCode)) ? flags.union(.maskNumericPad) : flags)
    }
  }
}

extension HostInput {
  @MainActor
  static func verifyKeyboardTarget(window: CGWindowID, canDeliver: () throws -> Bool, focusedWindowID: () async throws -> CGWindowID?) async throws -> Bool {
    guard try canDeliver(), try await focusedWindowID() == window else { return false }

    return try canDeliver()
  }

  enum SequenceFailure: Error, Equatable {
    case invalidSequence, postingUnavailable, focusChanged, layoutChanged, unresolvedKey(String)
  }

  @MainActor
  static func postLegacySequence(
    _ legacy: Command.KeyboardSequence.Legacy, lookup: (Command.KeyboardSequence.Legacy.Key) -> Int?, layoutIsCurrent: () -> Bool,
    stillFocused: () async throws -> Bool, postPair: (UInt16, CGEventFlags) throws -> Void,
  ) async throws -> Bool {
    try Task.checkCancellation()
    guard legacy.isValid else { throw SequenceFailure.invalidSequence }

    let pairs = try legacy.keys.map { key -> (UInt16, CGEventFlags) in
      guard let code = lookup(key).flatMap(UInt16.init(exactly:)), Command.KeyboardSequence.Key(keyCode: code).isValid else {
        throw SequenceFailure.unresolvedKey(key.label)
      }

      let modifiers: [Keyboard.Modifier] = key.modifiers.map {
        switch $0 {
        case .command: .leftCommand
        case .control: .leftControl
        case .option: .leftOption
        case .shift: .leftShift
        case .rightCommand: .rightCommand
        case .rightControl: .rightControl
        case .rightOption: .rightOption
        case .rightShift: .rightShift
        case .function: .function
        case .capsLock: .capsLock
        }
      }
      return (code, Keyboard.Shortcut(key: key.label, modifiers: modifiers).eventFlags(for: code))
    }
    let submitted = try await postSequence(
      Array(repeating: pairs, count: legacy.iterations).flatMap(\.self), sleep: {}, stillFocused: stillFocused,
    ) { code, flags in
      guard layoutIsCurrent() else { throw SequenceFailure.layoutChanged }

      try postPair(code, flags)
    }
    // v3 only waited after the whole command, never between key pairs.
    if submitted { try await Task.sleep(for: .milliseconds(1)) }
    return submitted
  }

  @MainActor
  static func postSequence<Key>(
    _ keys: [Key],
    sleep: () async throws -> Void = { try await Task.sleep(for: .milliseconds(150)) },
    stillFocused: () async throws -> Bool,
    postPair: (Key) throws -> Void,
  ) async throws -> Bool {
    for (index, key) in keys.enumerated() {
      if index > 0 { try await sleep() }
      try Task.checkCancellation()
      guard try await stillFocused() else {
        if index == 0 { return false }

        throw SequenceFailure.focusChanged
      }

      try Task.checkCancellation()
      try postPair(key)
    }
    return !keys.isEmpty
  }
}
