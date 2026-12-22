import AccessibilitySystem
import AppKit
import OSLog
import Spaces

@MainActor
enum ApplicationSpaceOpen {
  enum Failure: Error { case windowNotFocused }
  enum FocusOutcome: Equatable {
    case notAttempted
    case confirmed
    case unconfirmed
  }

  struct PinnedApplication {
    let application: NSRunningApplication
    let bundleIdentifier: String
    let processIdentifier: pid_t
    let launchDate: Date?
    let bundleURL: URL?

    init?(_ application: NSRunningApplication) {
      guard let bundleIdentifier = application.bundleIdentifier,
            application.processIdentifier > 0, !application.isTerminated else { return nil }

      self.application = application
      self.bundleIdentifier = bundleIdentifier
      processIdentifier = application.processIdentifier
      // macOS can omit the launch date; matches still requires the same live NSRunningApplication.
      launchDate = application.launchDate
      bundleURL = application.bundleURL
    }

    func matches(_ candidate: NSRunningApplication) -> Bool {
      !application.isTerminated && !candidate.isTerminated &&
        candidate == application && candidate.bundleIdentifier == bundleIdentifier &&
        candidate.processIdentifier == processIdentifier && candidate.launchDate == launchDate && candidate
        .bundleURL == bundleURL
    }

    func isCurrent(in running: [NSRunningApplication]) -> Bool {
      let live = running.filter { !$0.isTerminated && $0.bundleIdentifier == bundleIdentifier }
      return live.count == 1 && matches(live[0])
    }

    func isCurrent() -> Bool {
      isCurrent(in: NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier))
    }
  }

  private static let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "ApplicationSpaceOpen")

  /// A fallback is safe only when focus was not submitted at all.
  static func perform(
    focus: () async throws -> FocusOutcome,
    fallbackAuthorized: Bool,
    fallback: () async throws -> Bool,
  ) async throws -> Bool {
    try Task.checkCancellation()
    switch try await focus() {
    case .confirmed: return true
    case .unconfirmed: throw Failure.windowNotFocused
    case .notAttempted:
      try Task.checkCancellation()
      guard fallbackAuthorized else { return false }

      return try await fallback()
    }
  }

  /// Never activate an app before the fast jump; once focus is attempted, failure is final.
  static func focusExistingWindowOutcome(
    bundleID: String, from source: NSRunningApplication?, using spaces: Spaces.Navigator,
    history: PreviousWindowFocus, accessibility: AccessibilitySystem.Client,
    validate: (NSRunningApplication) -> Bool = { _ in true },
  ) async throws -> FocusOutcome {
    guard Spaces.canPostSwipe else { return .notAttempted }

    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    guard apps.count <= 1 else { return .unconfirmed }
    guard let app = apps.first, !app.isHidden else { return .notAttempted }
    guard let pinned = PinnedApplication(app), validate(app) else { return .unconfirmed }

    var target = history.lastWindow(in: app)
    if target == nil { target = try? await WindowFocusTarget.preferred(in: app, using: accessibility) }
    try Task.checkCancellation()
    guard pinned.isCurrent(), NSWorkspace.shared.frontmostApplication == source, !app.isHidden,
          validate(app) else { return .unconfirmed }

    if target?.exists(onScreenOnly: true) != true {
      guard let start = Spaces.snapshot(),
            let destination = destination(for: target, app: pinned, on: start),
            destination != start.currentID else { return .notAttempted }
      guard pinned.isCurrent(), validate(app), try await spaces.reveal(destination, from: start),
            pinned.isCurrent(), validate(app) else { return .unconfirmed }

      try Task.checkCancellation()
      let current = NSWorkspace.shared.frontmostApplication
      guard current == source || current == app else { return .unconfirmed }

      log.info("Reached application window's Space before activation.")
    }

    return try await focus(target, in: pinned, using: accessibility, validate: validate)
  }

  private static func focus(
    _ target: WindowFocusTarget?, in pinned: PinnedApplication, using accessibility: AccessibilitySystem.Client,
    validate: (NSRunningApplication) -> Bool,
  ) async throws -> FocusOutcome {
    // With no trusted AX window ID, let the app choose its window after landing.
    guard let target else { return .notAttempted }
    guard try await target.focus(using: accessibility), pinned.isCurrent(),
          validate(pinned.application) else { return .unconfirmed }

    return .confirmed
  }

  private static func destination(
    for target: WindowFocusTarget?, app: PinnedApplication, on start: Spaces.Snapshot,
  ) -> UInt64? {
    if let target { return Spaces.destination(for: target.id, in: start) }

    return singleWindowSpace(of: app.processIdentifier, on: start)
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
