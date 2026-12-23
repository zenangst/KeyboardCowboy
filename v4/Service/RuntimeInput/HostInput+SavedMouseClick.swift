import AccessibilitySystem
import AppKit
import ApplicationServices
import Carbon
import Commands
import MouseFeature

@MainActor
public extension HostInput {
  /// The manual workflow runner supplies the original target application.
  static func postSavedMouseClick(
    _ command: Command.Mouse, to application: NSRunningApplication?, expectedWindowID: CGWindowID? = nil,
  ) async throws -> Bool {
    guard let application, let launchDate = application.launchDate, !application.isTerminated else { return false }

    let pid = application.processIdentifier
    guard pid > 0, pid != getpid() else { return false }

    let accessibility = AccessibilitySystem.Client()
    let isFrontmost: @Sendable () -> Bool = {
      guard let current = NSWorkspace.shared.frontmostApplication else { return false }

      return current.processIdentifier == pid && current.launchDate == launchDate && !current.isTerminated
    }
    var source: AccessibilitySystem.Session.PointerFocus?
    return try await postSavedMouseClick(
      command,
      expectedWindowID: expectedWindowID,
      focus: .init(isFrontmost: isFrontmost, focusedWindow: {
        let snapshot = try await pointerSnapshot(pid, using: accessibility)
        source = snapshot?.1
        return snapshot?.0
      }),
      resolve: { anchor in
        try await Mouse.focusedTarget(
          at: anchor,
          applicationBundleIdentifier: application.bundleIdentifier,
          matching: source,
          using: accessibility,
        )
      },
      matchesFocusedHit: { point, id in
        guard let source else { return false }

        return try await accessibility.withApplication(processIdentifier: pid) { session in
          guard let focused = try session.focusedWindow(), try session.windowIDCandidate(for: focused) == id,
                try session.processIdentifier(of: focused) == pid
          else { return false }

          return try session
            .matchesPointerFocus(source, in: focused, at: point) { try session.processIdentifier(of: $0) == pid }
        }
      },
      post: { kind, point, id, stillFrontmost in
        try Mouse.postClick(kind, at: point, to: pid) {
          guard contains(point, window: id, pid: pid) else { return false }

          return stillFrontmost() && AXIsProcessTrusted() && CGPreflightPostEventAccess() &&
            !IsSecureEventInputEnabled()
        }
      },
      postAbsolute: { kind, x, y in
        try await postAbsoluteSavedMouseClick(
          kind, point: (x, y), pid: pid, isFrontmost: isFrontmost, using: accessibility,
        )
      },
    )
  }
}

@MainActor
extension HostInput {
  private static func pointerSnapshot(
    _ pid: pid_t, using accessibility: AccessibilitySystem.Client,
  ) async throws -> (CGWindowID, AccessibilitySystem.Session.PointerFocus)? {
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled() else {
      throw Mouse.PostingError.eventPostingUnavailable
    }

    return try await accessibility.withApplication(processIdentifier: pid) { session -> (
      CGWindowID,
      AccessibilitySystem.Session.PointerFocus
    )? in
      guard let window = try session.focusedWindow(),
            try session.read(.subrole, of: window) != NSAccessibility.Subrole.systemDialog.rawValue,
            try session.processIdentifier(of: window) == pid,
            let id = try session.windowIDCandidate(for: window),
            let focus = try session.pointerFocus(in: window) else { return nil }

      return (id, focus)
    }
  }

  private static func contains(_ point: CGPoint, window id: CGWindowID, pid: pid_t) -> Bool {
    let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    guard let rows = windowList as? [[String: Any]] else { return false }

    let matches = rows.filter { $0[kCGWindowNumber as String] as? CGWindowID == id }
    guard matches.count == 1, let row = matches.first,
          row[kCGWindowOwnerPID as String] as? pid_t == pid, row[kCGWindowLayer as String] as? Int == 0,
          let bounds = row[kCGWindowBounds as String] as? NSDictionary,
          let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
          [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite),
          frame.contains(point) else { return false }

    return true
  }

  struct ClickFocus {
    let isFrontmost: @MainActor () -> Bool
    let focusedWindow: @MainActor () async throws -> CGWindowID?
  }

  static func postSavedMouseClick(
    _ command: Command.Mouse, expectedWindowID: CGWindowID? = nil, focus: ClickFocus,
    resolve: (Mouse.Anchor) async throws -> CGPoint?,
    matchesFocusedHit: (CGPoint, CGWindowID) async throws -> Bool,
    post: (Mouse.ClickKind, CGPoint, CGWindowID, () -> Bool) throws -> Bool,
    postAbsolute: ((Mouse.ClickKind, Int, Int) async throws -> Bool)? = nil,
  ) async throws -> Bool {
    guard expectedWindowID != kCGNullWindowID else { return false }

    let isFrontmost = focus.isFrontmost
    var originalWindow: CGWindowID?
    return try await Mouse.executeSavedClick(command, resolve: { anchor in
      guard isFrontmost(), let id = try await focus.focusedWindow(), id != kCGNullWindowID,
            expectedWindowID == nil || expectedWindowID == id,
            isFrontmost() else { return nil }

      originalWindow = id
      return try await resolve(anchor)
    }, submitVerifiedAbsoluteClick: expectedWindowID == nil ? postAbsolute : nil, submitVerifiedClick: { kind, point in
      guard let id = originalWindow, isFrontmost(), try await matchesFocusedHit(point, id),
            isFrontmost() else { return false }

      try Task.checkCancellation()
      return try post(kind, point, id, isFrontmost)
    })
  }

  private static func postAbsoluteSavedMouseClick(
    _ kind: Mouse.ClickKind, point: (x: Int, y: Int), pid: pid_t, isFrontmost: @escaping @Sendable () -> Bool,
    using accessibility: AccessibilitySystem.Client,
  ) async throws -> Bool {
    guard isFrontmost() else { return false }
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled() else {
      throw Mouse.PostingError.eventPostingUnavailable
    }

    return try await accessibility.withApplication(processIdentifier: pid) { session in
      guard isFrontmost(), let window = try session.focusedWindow(),
            try session.read(.role, of: window) == .window,
            try session.processIdentifier(of: window) == pid,
            let id = try session.windowIDCandidate(for: window) else { return false }

      func subrole(of element: AccessibilitySystem.Element) throws -> String? {
        do {
          return try session.read(.subrole, of: element)
        } catch let error as AccessibilitySystem.Failure {
          guard error.kind == .noValue || error.kind == .attributeUnsupported else { throw error }

          return nil
        }
      }

      return try Mouse.postVerifiedAbsoluteClick(
        kind, legacyPoint: point, target: (pid, id),
      ) { point, windowID in
        guard isFrontmost(), try session.focusedWindow() == window,
              try session.windowIDCandidate(for: window) == windowID,
              try subrole(of: window) != NSAccessibility.Subrole.systemDialog.rawValue,
              let focused = try session.focusedElementInApplication(),
              try subrole(of: focused) != kAXSecureTextFieldSubrole as String else { return false }

        let hit = try session.element(at: point)
        guard try session.processIdentifier(of: hit) == pid,
              try session.window(containing: hit) == window,
              try subrole(of: hit) != kAXSecureTextFieldSubrole as String,
              try session.focusedElementInApplication() == focused else { return false }

        return true
      } stillAuthorized: {
        guard try session.focusedWindow() == window else { return false }

        try session.checkpoint()
        return isFrontmost() && !IsSecureEventInputEnabled()
      }
    }
  }
}
