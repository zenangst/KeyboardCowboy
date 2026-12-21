import AccessibilitySystem
import AppKit
import Carbon
import Commands
import MachPortSystem
import OSLog
import TextFeature

@MainActor
public extension HostInput {
  static func insertText(
    _ insertion: Command.Text.Insertion, to app: NSRunningApplication?,
    using poster: MachPortSystem.KeyboardEventPoster, layouts: KeyboardLayoutSession, requireTextFocus: Bool = false,
    retainFocusCheck: (@escaping @MainActor @Sendable () async throws -> Void) -> Void = { _ in },
  ) async throws -> Bool {
    func blocked(_ reason: GuardedTextFailure) -> Bool {
      if requireTextFocus {
        Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "InsertText")
          .debug("Insertion blocked: \(reason.rawValue, privacy: .public)")
      }
      return false
    }
    guard !insertion.input.isEmpty else { return blocked(.emptyInput) }
    guard !requireTextFocus || insertion.permitsKeyboardInsertion else { return blocked(.unsafeInput) }
    guard let app, app.processIdentifier != getpid(), let launch = app.launchDate else { return blocked(.focusChanged) }

    let pid = app.processIdentifier
    let ax = AccessibilitySystem.Client()
    let isFrontmost: @Sendable () -> Bool = {
      let frontmost = NSWorkspace.shared.frontmostApplication
      return frontmost?.processIdentifier == pid && frontmost?.launchDate == launch
    }
    if requireTextFocus, IsSecureEventInputEnabled() { return blocked(.secureInput) }
    guard isFrontmost(), let (windowID, focus) = try await ax.withApplication(
      processIdentifier: pid,
      { session -> (CGWindowID, AccessibilitySystem.Session.TextFocus?)? in
        guard let window = try session.focusedWindow(),
              let id = try session.windowIDCandidate(for: window) else { return nil }

        if !requireTextFocus { return (id, nil) }
        guard !IsSecureEventInputEnabled(), let focus = try session.textFocus(in: window) else { return nil }

        return (id, focus)
      },
    ) else { return blocked(.focusChanged) }

    let target = TextTarget(pid: pid, isFrontmost: isFrontmost, windowID: windowID, focus: focus)
    let delivery = TextDelivery(ax: ax, target: target, poster: poster)
    try await delivery.insert(insertion, layouts: layouts)
    if requireTextFocus {
      retainFocusCheck { try await ax.withApplication(processIdentifier: pid, target.verify) }
    }
    return true
  }
}

extension HostInput {
  private struct TextTarget: Sendable {
    let pid: pid_t
    let isFrontmost: @Sendable () -> Bool
    let windowID: CGWindowID
    let focus: AccessibilitySystem.Session.TextFocus?

    func verify(_ session: AccessibilitySystem.Session) throws {
      guard !IsSecureEventInputEnabled() else { throw GuardedTextFailure.secureInput }
      guard isFrontmost(), let window = try session.focusedWindow(),
            try session.windowIDCandidate(for: window) == windowID else { throw GuardedTextFailure.focusChanged }

      if let focus {
        guard try session.matchesTextFocus(focus, in: window) else { throw GuardedTextFailure.focusChanged }
      } else if let field = try session.focusedElementInApplication() {
        let subrole = try? session.read(.subrole, of: field)
        if subrole == kAXSecureTextFieldSubrole as String { throw GuardedTextFailure.secureInput }
      }
    }

    func write(_ text: String, in session: AccessibilitySystem.Session) throws -> Bool {
      try verify(session)
      guard let field = try session.focusedElementInApplication() else {
        if focus != nil { throw GuardedTextFailure.focusChanged }
        return false
      }

      if focus != nil {
        do {
          guard try session.isSettable(.selectedText, of: field) else { return false }
        } catch let error as AccessibilitySystem.Failure where error.kind == .attributeUnsupported {
          return false
        }
      } else if (try? session.read(.selectedText, of: field)) == nil { return false }

      try verify(session)
      guard try session.focusedElementInApplication() == field else { throw GuardedTextFailure.focusChanged }

      // A failed write can have taken effect. Never retry it as a paste.
      try session.write(.selectedText, value: text, to: field)
      return true
    }
  }

  @MainActor private struct TextDelivery {
    let ax: AccessibilitySystem.Client
    let target: TextTarget
    let poster: MachPortSystem.KeyboardEventPoster

    func verifyTarget() async throws {
      try await ax.withApplication(processIdentifier: target.pid, target.verify)
      try Task.checkCancellation()
    }

    func postPair(_ code: CGKeyCode, flags: CGEventFlags = [], unicode: String? = nil) throws {
      try Task.checkCancellation()
      guard target.isFrontmost() else { throw GuardedTextFailure.focusChanged }
      guard CGPreflightPostEventAccess() else { throw GuardedTextFailure.postingDenied }
      guard !IsSecureEventInputEnabled() else { throw GuardedTextFailure.secureInput }

      let down = try poster.createEvent(keyCode: code, action: .down, flags: flags)
      let up = try poster.createEvent(keyCode: code, action: .up, flags: flags)
      if let unicode {
        let units = Array(unicode.utf16)
        units.withUnsafeBufferPointer {
          down.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress!)
          up.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress!)
        }
      }
      down.postToPid(target.pid)
      up.postToPid(target.pid)
    }

    func paste(_ text: String) async throws {
      try await verifyTarget()
      try await TextClipboard.shared.withTemporaryText(text) { lease in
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

    func insert(_ insertion: Command.Text.Insertion, layouts: KeyboardLayoutSession) async throws {
      switch insertion.mode {
      case .instant:
        try await insertInstantly(attempt: {
          let target = target
          return try await ax.withApplication(processIdentifier: target.pid) { session in
            try target.write(insertion.input, in: session)
          }
        }, paste: { try await paste(insertion.input) })
      case .paste:
        try await paste(insertion.input)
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
    }
  }
}

extension HostInput {
  package enum GuardedTextFailure: String,
    Error { case emptyInput, unsafeInput, focusChanged, secureInput, postingDenied }

  @MainActor
  static func insertInstantly(attempt: () async throws -> Bool, paste: () async throws -> Void) async throws {
    if try await attempt() { return }
    try Task.checkCancellation()
    try await paste()
  }
}
