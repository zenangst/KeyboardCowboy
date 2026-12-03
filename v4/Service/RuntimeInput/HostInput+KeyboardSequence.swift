import AccessibilitySystem
import AppKit
import Carbon
import Commands
import MachPortSystem

public extension HostInput {
  /// Submit bounded key pairs to the original frontmost application only,
  /// validating its focused window before every pair.
  @MainActor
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

    guard targetIsFrontmost(), let window = try await focusedWindowID() else { return false }

    return try await postSequence(
      sequence.keys, stillFocused: {
        guard targetIsFrontmost(), try await focusedWindowID() == window else { return false }

        return targetIsFrontmost()
      },
      postPair: { key in
        guard CGPreflightPostEventAccess(), !IsSecureEventInputEnabled() else { throw SequenceFailure.postingUnavailable }

        let flags = key.modifiers.reduce(into: CGEventFlags()) { flags, modifier in
          switch modifier {
          case .command: flags.insert(.maskCommand)
          case .control: flags.insert(.maskControl)
          case .option: flags.insert(.maskAlternate)
          case .shift: flags.insert(.maskShift)
          }
        }
        let down = try poster.createEvent(keyCode: key.keyCode, action: .down, flags: flags)
        let up = try poster.createEvent(keyCode: key.keyCode, action: .up, flags: flags)
        guard targetIsFrontmost() else { throw SequenceFailure.focusChanged }

        down.postToPid(pid)
        up.postToPid(pid)
      },
    )
  }
}

extension HostInput {
  enum SequenceFailure: Error, Equatable { case invalidSequence, postingUnavailable, focusChanged }

  @MainActor
  static func postSequence(
    _ keys: [Command.KeyboardSequence.Key],
    sleep: () async throws -> Void = { try await Task.sleep(for: .milliseconds(150)) },
    stillFocused: () async throws -> Bool,
    postPair: (Command.KeyboardSequence.Key) throws -> Void,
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
