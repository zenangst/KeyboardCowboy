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
    using poster: MachPortSystem.KeyboardEventPoster, requireOriginalFocus: Bool = false,
    pinnedLayout: KeyCodeSystem.Layout.ShortcutLookup? = nil,
  ) async throws -> Bool {
    guard sequence.isValid else { throw SequenceFailure.invalidSequence }

    let target = KeyboardProcess(application)
    func stillFocused() -> Bool {
      let focusPolicy: KeystrokeDelivery = requireOriginalFocus ? .originalApp : delivery
      return focusPolicy.destination(
        original: target,
        frontmost: KeyboardProcess(NSWorkspace.shared.frontmostApplication),
      ) != nil
    }
    func postPair(_ code: UInt16, _ flags: CGEventFlags) throws {
      try submitKeyboardPair(
        code, flags, delivery: delivery, original: target, using: poster, requireOriginalFocus: requireOriginalFocus,
      )
    }
    let layout = sequence.layoutPlayback == nil
      ? nil
      : try pinnedLayout ?? KeyCodeSystem.Layout.ShortcutLookup.current()
    return try await playKeyboardSequence(
      sequence, lookup: { layout?.keyCode(for: $0.label, expectedFixedCode: $0.expectedKeyCode) },
      layoutIsCurrent: { layout?.isCurrent ?? true }, stillFocused: stillFocused, postPair: postPair,
    )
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
    using poster: MachPortSystem.KeyboardEventPoster, requireOriginalFocus: Bool = false,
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

    let current = requireOriginalFocus || delivery == .originalApp ? frontmost() : nil
    guard !requireOriginalFocus || (original != nil && original == current),
          let destination = delivery.destination(original: original, frontmost: current)
    else { throw SequenceFailure.focusChanged }

    try Task.checkCancellation()

    // Once down is submitted, finish the pair at the chosen destination.
    post(down, destination)
    post(up, destination)
  }

  enum SequenceFailure: Error, Equatable {
    case invalidSequence, postingUnavailable, focusChanged, layoutChanged, unresolvedKey(String)
  }

  package static func resolveLayoutKeys(
    _ playback: Command.KeyboardSequence.LayoutPlayback, lookup: (Command.KeyboardSequence.LayoutPlayback.Key) -> Int?,
  ) throws -> [(code: UInt16, flags: CGEventFlags)] {
    try playback.keys.map { key in try resolveLayoutKey(key, lookup: lookup) }
  }

  private static func resolveLayoutKey(
    _ key: Command.KeyboardSequence.LayoutPlayback.Key,
    lookup: (Command.KeyboardSequence.LayoutPlayback.Key) -> Int?,
  ) throws -> (code: UInt16, flags: CGEventFlags) {
    guard let code = lookup(key).flatMap(UInt16.init(exactly:)),
          Command.KeyboardSequence.Key(keyCode: code).isValid
    else {
      throw SequenceFailure.unresolvedKey(key.label)
    }

    let modifiers = key.modifiers.map(playbackModifier)
    return (code, Keyboard.Shortcut(key: key.label, modifiers: modifiers).eventFlags(for: code))
  }

  private static func playbackModifier(
    _ modifier: Command.KeyboardSequence.LayoutPlayback.Key.Modifier,
  ) -> Keyboard.Modifier {
    switch modifier {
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

  package static func resolveKeyboardSequence(
    _ sequence: Command.KeyboardSequence, lookup: (Command.KeyboardSequence.LayoutPlayback.Key) -> Int?,
  ) throws -> [(code: UInt16, flags: CGEventFlags)] {
    guard sequence.isValid else { throw SequenceFailure.invalidSequence }

    let pairs: [(UInt16, CGEventFlags)]
    let playback = sequence.layoutPlayback
    if let playback {
      let resolved = try resolveLayoutKeys(playback, lookup: lookup)
      pairs = Array(repeating: resolved, count: playback.iterations).flatMap(\.self)
    } else {
      pairs = sequence.keys.map { key in
        let flags = key.modifiers.reduce(into: CGEventFlags()) { flags, modifier in
          switch modifier {
          case .command: flags.insert(.maskCommand)
          case .control: flags.insert(.maskControl)
          case .option: flags.insert(.maskAlternate)
          case .shift: flags.insert(.maskShift)
          }
        }
        return (key.keyCode, KeyCodeSystem.keypad.contains(Int(key.keyCode)) ? flags.union(.maskNumericPad) : flags)
      }
    }
    return pairs
  }

  @MainActor
  static func playKeyboardSequence(
    _ sequence: Command.KeyboardSequence, lookup: (Command.KeyboardSequence.LayoutPlayback.Key) -> Int?,
    layoutIsCurrent: () -> Bool,
    stillFocused: () async throws -> Bool, postPair: (UInt16, CGEventFlags) throws -> Void,
  ) async throws -> Bool {
    try Task.checkCancellation()
    let pairs = try resolveKeyboardSequence(sequence, lookup: lookup)
    let playback = sequence.layoutPlayback
    let submitted = try await postSequence(pairs, sleep: {
      if playback == nil { try await Task.sleep(for: .milliseconds(150)) }
    }, stillFocused: stillFocused, postPair: { code, flags in
      guard playback == nil || layoutIsCurrent() else { throw SequenceFailure.layoutChanged }

      try postPair(code, flags)
    })
    if submitted, playback != nil { try await Task.sleep(for: .milliseconds(1)) }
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
  func destination(
    original: HostInput.KeyboardProcess?,
    frontmost: @autoclosure () -> HostInput.KeyboardProcess?,
  ) -> HostInput.KeyboardDestination? {
    switch self {
    case .systemWide: return .systemWide
    case .originalApp:
      guard let original, original == frontmost() else { return nil }

      return .process(original.pid)
    }
  }
}
