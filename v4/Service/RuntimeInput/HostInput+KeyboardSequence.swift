import AppKit
import Carbon
import Commands
import KeyboardFeature
import KeyCodeSystem
import MachPortSystem

@MainActor
public extension HostInput {
  enum KeystrokeDelivery: String, Sendable {
    case systemWide, originalApp
  }

  static func postKeyboardSequence(
    _ sequence: Command.KeyboardSequence, delivery: KeystrokeDelivery, to application: NSRunningApplication?,
    using poster: MachPortSystem.KeyboardEventPoster,
  ) async throws -> Bool {
    guard sequence.isValid else { throw SequenceFailure.invalidSequence }

    let target = KeyboardProcess(application)
    func stillFocused() -> Bool {
      delivery.destination(original: target, frontmost: KeyboardProcess(NSWorkspace.shared.frontmostApplication)) != nil
    }
    func postPair(_ code: UInt16, _ flags: CGEventFlags) throws {
      try submitKeyboardPair(code, flags, delivery: delivery, original: target, using: poster)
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

  static func postKeyboardPair(
    _ code: UInt16, _ flags: CGEventFlags, delivery: KeystrokeDelivery, to application: NSRunningApplication?,
    using poster: MachPortSystem.KeyboardEventPoster,
  ) throws {
    try submitKeyboardPair(code, flags, delivery: delivery, original: KeyboardProcess(application), using: poster)
  }
}

extension HostInput {
  struct KeyboardProcess: Equatable {
    let pid: pid_t
    let launchDate: Date

    init(pid: pid_t, launchDate: Date) {
      self.pid = pid
      self.launchDate = launchDate
    }

    @MainActor
    init?(_ app: NSRunningApplication?) {
      guard let app, !app.isTerminated, app.processIdentifier > 0, app.processIdentifier != getpid(),
            let launchDate = app.launchDate else { return nil }

      self.init(pid: app.processIdentifier, launchDate: launchDate)
    }
  }

  enum KeyboardDestination: Equatable {
    case systemWide, process(pid_t)
  }

  @MainActor
  static func submitKeyboardPair(
    _ code: UInt16, _ flags: CGEventFlags, delivery: KeystrokeDelivery, original: KeyboardProcess?,
    using poster: MachPortSystem.KeyboardEventPoster,
    canPost: () -> Bool = { CGPreflightPostEventAccess() && !IsSecureEventInputEnabled() },
    frontmost: () -> KeyboardProcess? = { KeyboardProcess(NSWorkspace.shared.frontmostApplication) },
    post: (CGEvent, KeyboardDestination) -> Void = { event, destination in
      switch destination {
      case .systemWide: event.post(tap: .cghidEventTap)
      case let .process(pid): event.postToPid(pid)
      }
    },
  ) throws {
    let down = try poster.createEvent(keyCode: code, action: .down, flags: flags)
    let up = try poster.createEvent(keyCode: code, action: .up, flags: flags)
    guard canPost() else { throw SequenceFailure.postingUnavailable }
    guard let destination = delivery.destination(original: original, frontmost: frontmost()) else { throw SequenceFailure.focusChanged }

    post(down, destination)
    post(up, destination)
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

private extension HostInput.KeystrokeDelivery {
  func destination(original: HostInput.KeyboardProcess?, frontmost: @autoclosure () -> HostInput.KeyboardProcess?) -> HostInput.KeyboardDestination? {
    switch self {
    case .systemWide: return .systemWide
    case .originalApp:
      guard let original, original == frontmost() else { return nil }

      return .process(original.pid)
    }
  }
}
