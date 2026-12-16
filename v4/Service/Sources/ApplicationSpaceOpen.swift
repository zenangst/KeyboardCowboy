import AccessibilitySystem
import AppKit
import OSLog
import Spaces

@MainActor
enum ApplicationSpaceOpen {
  enum Failure: Error { case windowNotFocused }
  private static let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "ApplicationSpaceOpen")

  /// Nil requests ordinary Launch Services behavior. Never activate an app before the fast jump.
  static func focusExistingWindow(
    bundleID: String, from source: NSRunningApplication?, using spaces: Spaces.Navigator,
    history: PreviousWindowFocus, accessibility: AccessibilitySystem.Client,
    validate: (NSRunningApplication) -> Bool = { _ in true },
  ) async throws -> Bool? {
    guard Spaces.canPostSwipe else { return nil }

    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    guard apps.count == 1, let app = apps.first, !app.isHidden else { return nil }
    guard validate(app) else { return false }

    var target = history.lastWindow(in: app)
    if target == nil { target = try? await WindowFocusTarget.preferred(in: app, using: accessibility) }
    try Task.checkCancellation()
    guard NSWorkspace.shared.frontmostApplication == source, !app.isTerminated, !app.isHidden, validate(app) else { return false }

    if let target, target.exists(onScreenOnly: true) {
      return try await target.focus(using: accessibility) ? true : nil
    }
    guard let start = Spaces.snapshot() else { return nil }

    let destination = if let target {
      Spaces.destination(for: target.id, in: start)
    } else {
      singleWindowSpace(of: app.processIdentifier, on: start)
    }
    guard let destination, destination != start.currentID else { return nil }
    guard validate(app), try await spaces.reveal(destination, from: start), validate(app) else { return false }

    log.info("Reached application window's Space before activation.")

    if let target {
      guard try await target.focus(using: accessibility) else { throw Failure.windowNotFocused }

      return true
    }
    // With no trusted AX window ID, let the app choose its window after landing.
    return nil
  }

  private static func singleWindowSpace(of pid: pid_t, on start: Spaces.Snapshot) -> UInt64? {
    let inventory = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    let memberships = inventory.compactMap { row -> [UInt64]? in
      guard row[kCGWindowOwnerPID as String] as? pid_t == pid, row[kCGWindowLayer as String] as? Int == 0,
            let id = row[kCGWindowNumber as String] as? CGWindowID,
            let alpha = row[kCGWindowAlpha as String] as? Double, alpha > 0,
            let bounds = row[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
            frame.width > 100, frame.height > 100 else { return nil }

      return Spaces.windowSpaceIDs(id)
    }
    return uniqueDestination(memberships, on: start.orderedIDs)
  }

  nonisolated static func uniqueDestination(_ memberships: [[UInt64]], on display: [UInt64]) -> UInt64? {
    let spaces = Set(memberships.joined())
    guard spaces.count == 1, let destination = spaces.first, display.contains(destination) else { return nil }

    return destination
  }
}
