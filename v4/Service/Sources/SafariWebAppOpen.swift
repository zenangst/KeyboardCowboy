import AccessibilitySystem
import AppKit
import ApplicationServices
import OSLog

@MainActor
enum SafariWebAppOpen {
  private static let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "SafariWebAppOpen")

  static func applies(to url: URL, bundleID: String) -> Bool {
    bundleID.lowercased().hasPrefix("com.apple.safari.webapp.")
      && ["http", "https"].contains(url.scheme?.lowercased() ?? "")
  }

  static func deliver(
    _ url: URL, bundleID: String, history: PreviousWindowFocus, accessibility: AccessibilitySystem.Client,
    open: () async throws -> Bool,
  ) async throws -> Bool {
    guard AXIsProcessTrusted() else { return try await open() }
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    guard apps.count == 1, let app = apps.first, !app.isHidden,
          let target = try await bestEffort({ try await prepare(app, history: history, accessibility: accessibility) })
    else { return try await open() }

    if try await bestEffort({ try await matchingWindow(url, in: target, accessibility: accessibility) }) == target.id,
       NSWorkspace.shared.frontmostApplication == app {
      log.info("Reused the requested URL in the preferred window")
      return true
    }

    let preferences = [target.id] + history.recentWindows(in: app).map(\.id)
    guard try await open() else { return false }

    // Safari can keep the URL in another existing window without focusing it.
    // Give a new navigation time to land before raising a verified match.
    _ = try await bestEffort {
      for _ in 0 ..< 8 {
        guard NSWorkspace.shared.frontmostApplication == app, !app.isTerminated else { return false }
        if try await matchingWindow(url, in: target, accessibility: accessibility) == target.id { return true }
        try await Task.sleep(for: .milliseconds(100))
      }
      guard NSWorkspace.shared.frontmostApplication == app, !app.isTerminated,
            let id = try await matchingWindow(url, in: target, accessibility: accessibility, preferences: preferences),
            NSWorkspace.shared.frontmostApplication == app else { return false }

      let match = WindowFocusTarget(id: id, pid: target.pid, launchDate: target.launchDate)
      let focused = try await match.focus(using: accessibility)
      if focused { log.info("Focused a window showing the requested URL after Safari's handoff") }
      return focused
    }
    return true
  }

  private static func prepare(
    _ app: NSRunningApplication, history: PreviousWindowFocus, accessibility: AccessibilitySystem.Client,
  ) async throws -> WindowFocusTarget? {
    let source = NSWorkspace.shared.frontmostApplication
    let target: WindowFocusTarget?
    if source == app {
      target = try await WindowFocusTarget.focused(in: app, using: accessibility)
    } else {
      // Safari retains its key/main window when backgrounded. The window
      // observer can miss a focus change immediately before an app switch.
      target = try await bestEffort({ try await WindowFocusTarget.preferred(in: app, using: accessibility) })
        ?? history.lastWindow(in: app)
    }
    guard let target, NSWorkspace.shared.frontmostApplication == source else { return nil }
    if source != app, try await !target.focus(using: accessibility) { return nil }
    try Task.checkCancellation()
    log.info("Prepared the last active Safari web app window")
    return target
  }

  private static func matchingWindow(
    _ url: URL, in target: WindowFocusTarget, accessibility: AccessibilitySystem.Client, preferences: [CGWindowID] = [],
  ) async throws -> CGWindowID? {
    try await accessibility.withApplication(processIdentifier: target.pid) { session in
      if preferences.isEmpty {
        guard let window = try session.focusedWindow(), try session.windowIDCandidate(for: window) == target.id,
              try matches(window, url: url, in: session) else {
          return nil
        }
        return target.id
      }

      var matching: [CGWindowID] = []
      for window in try session.windows() {
        guard let id = try session.windowIDCandidate(for: window),
              WindowFocusTarget(id: id, pid: target.pid, launchDate: target.launchDate).exists(onScreenOnly: true),
              try matches(window, url: url, in: session) else { continue }

        matching.append(id)
      }
      return preferredMatch(matching, preferences: preferences)
    }
  }

  nonisolated static func preferredMatch(_ matching: [CGWindowID], preferences: [CGWindowID]) -> CGWindowID? {
    preferences.first(where: matching.contains) ?? matching.first
  }

  nonisolated private static func matches(
    _ window: AccessibilitySystem.Element, url: URL, in session: AccessibilitySystem.Session,
  ) throws -> Bool {
    try session.firstValue(of: .url, atRole: .webArea, under: window,
                           includingRoot: true, missingValue: .skipNoValueOrUnsupported) == url
  }

  private static func bestEffort<T>(_ operation: () async throws -> T?) async throws -> T? {
    do {
      return try await operation()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      try Task.checkCancellation()
      return nil
    }
  }
}
