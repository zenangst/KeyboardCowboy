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
    _ command: Command.Mouse, to application: NSRunningApplication?,
  ) async throws -> Bool {
    guard let application, let launchDate = application.launchDate, !application.isTerminated else { return false }

    let pid = application.processIdentifier
    guard pid > 0, pid != getpid() else { return false }

    let accessibility = AccessibilitySystem.Client()
    return try await postSavedMouseClick(
      command,
      isFrontmost: {
        guard let current = NSWorkspace.shared.frontmostApplication else { return false }

        return current.processIdentifier == pid && current.launchDate == launchDate && !current.isTerminated
      },
      focusedWindow: {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled() else {
          throw Mouse.PostingError.eventPostingUnavailable
        }

        return try await accessibility.withApplication(processIdentifier: pid) { session in
          guard let window = try session.focusedWindow(),
                try session.read(.subrole, of: window) != NSAccessibility.Subrole.systemDialog.rawValue,
                try session.processIdentifier(of: window) == pid else { return nil }

          return try session.windowIDCandidate(for: window)
        }
      },
      resolve: { anchor in
        try await Mouse.focusedTarget(
          at: anchor,
          applicationBundleIdentifier: application.bundleIdentifier,
          using: accessibility,
        )
      },
      matchesFocusedHit: { point, id in
        try await accessibility.withApplication(processIdentifier: pid) { session in
          guard let focused = try session.focusedWindow(), try session.windowIDCandidate(for: focused) == id,
                try session.window(at: point) == focused, try session.processIdentifier(of: focused) == pid
          else { return false }

          let element = try session.focusedElementInApplication()
          let subrole = element.flatMap { try? session.read(.subrole, of: $0) }
          guard subrole != kAXSecureTextFieldSubrole as String else { return false }

          return try session.focusedWindow() == focused
        }
      },
      post: { kind, point, id, stillFrontmost in
        try Mouse.postClick(kind, at: point, to: pid) {
          let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
          guard let rows = windowList as? [[String: Any]] else { return false }

          let matches = rows.filter { $0[kCGWindowNumber as String] as? CGWindowID == id }
          guard matches.count == 1, let row = matches.first,
                row[kCGWindowOwnerPID as String] as? pid_t == pid, row[kCGWindowLayer as String] as? Int == 0,
                let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite),
                frame.contains(point) else { return false }

          return stillFrontmost()
        }
      },
    )
  }
}

@MainActor
extension HostInput {
  static func postSavedMouseClick(
    _ command: Command.Mouse, isFrontmost: @escaping () -> Bool,
    focusedWindow: () async throws -> CGWindowID?,
    resolve: (Mouse.Anchor) async throws -> CGPoint?,
    matchesFocusedHit: (CGPoint, CGWindowID) async throws -> Bool,
    post: (Mouse.ClickKind, CGPoint, CGWindowID, () -> Bool) throws -> Bool,
  ) async throws -> Bool {
    var originalWindow: CGWindowID?
    return try await Mouse.executeSavedClick(command, resolve: { anchor in
      guard isFrontmost(), let id = try await focusedWindow(), id != kCGNullWindowID,
            isFrontmost() else { return nil }

      originalWindow = id
      return try await resolve(anchor)
    }, submitVerifiedClick: { kind, point in
      guard let id = originalWindow, isFrontmost(), try await matchesFocusedHit(point, id),
            isFrontmost() else { return false }

      try Task.checkCancellation()
      return try post(kind, point, id, isFrontmost)
    })
  }
}
