import AccessibilitySystem
import AppKit
import Carbon
import Commands
import MachPortSystem
import TextFeature

public extension HostInput {
  @MainActor
  static func insertText(
    _ insertion: Command.Text.Insertion, to app: NSRunningApplication?,
    using poster: MachPortSystem.KeyboardEventPoster, layouts: KeyboardLayoutSession, requireTextFocus: Bool = false,
    retainFocusCheck: (@escaping @MainActor @Sendable () async throws -> Void) -> Void = { _ in },
  ) async throws -> Bool {
    guard !insertion.input.isEmpty, !requireTextFocus || insertion.permitsKeyboardInsertion,
          let app, app.processIdentifier != getpid(),
          let launch = app.launchDate else { return false }

    let pid = app.processIdentifier
    let ax = AccessibilitySystem.Client()
    let isFrontmost: @Sendable () -> Bool = {
      let frontmost = NSWorkspace.shared.frontmostApplication
      return frontmost?.processIdentifier == pid && frontmost?.launchDate == launch
    }
    guard isFrontmost(), let (windowID, focus) = try await ax.withApplication(processIdentifier: pid, { session -> (CGWindowID, AccessibilitySystem.Session.TextFocus?)? in
      guard let window = try session.focusedWindow(), let id = try session.windowIDCandidate(for: window) else { return nil }

      if !requireTextFocus { return (id, nil) }
      guard !IsSecureEventInputEnabled(), let focus = try session.textFocus(in: window) else { return nil }

      return (id, focus)
    }) else { return false }

    let verify: @Sendable (AccessibilitySystem.Session) throws -> Void = { session in
      guard !IsSecureEventInputEnabled() else { throw GuardedTextFailure.secureInput }
      guard isFrontmost(), let window = try session.focusedWindow(),
            try session.windowIDCandidate(for: window) == windowID else { throw GuardedTextFailure.focusChanged }

      if let focus {
        guard try session.matchesTextFocus(focus, in: window) else { throw GuardedTextFailure.focusChanged }
      } else if let field = try session.focusedElementInApplication(),
         (try? session.read(.subrole, of: field)) == kAXSecureTextFieldSubrole as String {
        throw GuardedTextFailure.secureInput
      }
    }
    func verifyTarget() async throws {
      try await ax.withApplication(processIdentifier: pid, verify)
      try Task.checkCancellation()
    }
    func postPair(_ code: CGKeyCode, flags: CGEventFlags = [], unicode: String? = nil) throws {
      try Task.checkCancellation()
      guard isFrontmost() else { throw GuardedTextFailure.focusChanged }
      guard CGPreflightPostEventAccess(), !IsSecureEventInputEnabled() else { throw GuardedTextFailure.secureInput }

      let down = try poster.createEvent(keyCode: code, action: .down, flags: flags)
      let up = try poster.createEvent(keyCode: code, action: .up, flags: flags)
      if let unicode {
        let units = Array(unicode.utf16)
        units.withUnsafeBufferPointer {
          down.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress!)
          up.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress!)
        }
      }
      down.postToPid(pid)
      up.postToPid(pid)
    }
    func paste() async throws {
      try await verifyTarget()
      try await TextClipboard.shared.withTemporaryText(insertion.input) { lease in
        try await verifyTarget()
        guard lease.ownsBoard else { throw TextClipboard.Failure.ownershipLost }

        try postPair(CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
        let deadline = lease.markPastePosted()
        // Once Paste is queued, don't expose the previous clipboard early if
        // the workflow is cancelled before the receiver consumes the event.
        await Task { try? await ContinuousClock().sleep(until: deadline, tolerance: .zero) }.value
        try Task.checkCancellation()
      }
    }

    switch insertion.mode {
    case .instant:
      let inserted = try await ax.withApplication(processIdentifier: pid) { session in
        try verify(session)
        guard let field = try session.focusedElementInApplication() else { return false }

        if requireTextFocus {
          do {
            guard try session.isSettable(.selectedText, of: field) else { return false }
          } catch let error as AccessibilitySystem.Failure where error.kind == .attributeUnsupported {
            return false
          }
        } else if (try? session.read(.selectedText, of: field)) == nil { return false }

        try verify(session)
        guard try session.focusedElementInApplication() == field else { throw GuardedTextFailure.focusChanged }

        // A failed write can have taken effect. Never retry it as a paste.
        try session.write(.selectedText, value: insertion.input, to: field)
        return true
      }
      if !inserted { try await paste() }
    case .paste:
      try await paste()
    case .typing:
      let typing = textTyping(layouts: layouts, post: { code, event, modifiers in
        guard event == .down else { return }
        guard let key = CGKeyCode(exactly: code) else { throw PostingError.invalidKeyCode(code) }

        try postPair(key, flags: textFlags(modifiers))
      }, postUnmapped: { try postPair(0, unicode: $0) })
      for (index, character) in insertion.input.enumerated() {
        if index > 0 { try await Task.sleep(for: .milliseconds(20)) }
        try await verifyTarget()
        try await typing(.init(input: String(character), mode: .typing))
      }
    }
    if insertion.actions.contains(.insertEnter) {
      try await Task.sleep(for: .milliseconds(50))
      try await verifyTarget()
      try postPair(CGKeyCode(kVK_Return))
    }
    if requireTextFocus {
      retainFocusCheck { try await ax.withApplication(processIdentifier: pid, verify) }
    }
    return true
  }
}

private enum GuardedTextFailure: Error { case focusChanged, secureInput }
