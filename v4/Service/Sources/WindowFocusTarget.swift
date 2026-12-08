import AccessibilitySystem
import AppKit

struct WindowFocusTarget: Equatable, Sendable {
  let id: CGWindowID
  let pid: pid_t
  let launchDate: Date?
  private let undatedApplication: NSRunningApplication?

  init(id: CGWindowID, pid: pid_t, launchDate: Date?, undatedApplication: NSRunningApplication? = nil) {
    self.id = id
    self.pid = pid
    self.launchDate = launchDate
    self.undatedApplication = undatedApplication
  }

  private init(id: CGWindowID, app: NSRunningApplication) {
    let date = app.launchDate
    self.init(id: id, pid: app.processIdentifier, launchDate: date, undatedApplication: date == nil ? app : nil)
  }

  func matches(_ app: NSRunningApplication) -> Bool {
    guard app.processIdentifier == pid, !app.isTerminated else { return false }

    if let launchDate { return app.launchDate == launchDate }
    return undatedApplication == app && undatedApplication?.isTerminated == false
  }

  func replacingWindow(with id: CGWindowID) -> Self {
    Self(id: id, pid: pid, launchDate: launchDate, undatedApplication: undatedApplication)
  }

  @MainActor
  static func preferred(
    in app: NSRunningApplication, using accessibility: AccessibilitySystem.Client,
  ) async throws -> Self? {
    guard app.processIdentifier != getpid(), !app.isTerminated else { return nil }

    let pid = app.processIdentifier
    return try await accessibility.withApplication(processIdentifier: pid) { session in
      for read in [session.focusedWindow, session.mainWindow] {
        guard let window = try read(),
              try session.read(.subrole, of: window) != NSAccessibility.Subrole.systemDialog.rawValue,
              let id = try session.windowIDCandidate(for: window) else { continue }

        let target = Self(id: id, app: app)
        if target.matches(app), target.exists(onScreenOnly: false) { return target }
      }
      return nil
    }
  }

  @MainActor
  static func focused(
    in app: NSRunningApplication?, using accessibility: AccessibilitySystem.Client,
  ) async throws -> Self? {
    guard let app, app.processIdentifier != getpid(), !app.isTerminated,
          NSWorkspace.shared.frontmostApplication == app else { return nil }

    let pid = app.processIdentifier
    let id = try await accessibility.withApplication(processIdentifier: pid) { session -> CGWindowID? in
      guard let window = try session.focusedWindow(),
            try session.read(.subrole, of: window) != NSAccessibility.Subrole.systemDialog.rawValue else { return nil }

      return try session.windowIDCandidate(for: window)
    }
    guard let id, NSWorkspace.shared.frontmostApplication == app else { return nil }

    let target = Self(id: id, app: app)
    return target.matches(app) && target.exists(onScreenOnly: true) ? target : nil
  }

  func exists(onScreenOnly: Bool) -> Bool {
    let options: CGWindowListOption = [onScreenOnly ? .optionOnScreenOnly : .optionAll, .excludeDesktopElements]
    let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    return rows.contains {
      $0[kCGWindowNumber as String] as? CGWindowID == id
        && $0[kCGWindowOwnerPID as String] as? pid_t == pid
        && $0[kCGWindowLayer as String] as? Int == 0
    }
  }

  @MainActor
  func focus(using accessibility: AccessibilitySystem.Client) async throws -> Bool {
    guard exists(onScreenOnly: true), let app = NSRunningApplication(processIdentifier: pid),
          matches(app), !app.isHidden,
          let frontmost = NSWorkspace.shared.frontmostApplication else { return false }

    if frontmost == app, try await Self.focused(in: app, using: accessibility) == self { return true }

    let raised = try await accessibility.withApplication(processIdentifier: pid) { session in
      let matches = try session.windows().filter { try session.windowIDCandidate(for: $0) == id }
      guard matches.count == 1, let window = matches.first,
            try session.read(.subrole, of: window) != NSAccessibility.Subrole.systemDialog.rawValue,
            self.matches(app), !app.isHidden,
            exists(onScreenOnly: true), NSWorkspace.shared.frontmostApplication == frontmost
      else { return false }

      try session.perform(.raise, on: window)
      return true
    }
    guard raised else { return false }

    if NSWorkspace.shared.frontmostApplication != app {
      guard NSWorkspace.shared.frontmostApplication == frontmost, app.activate(from: frontmost) else { return false }
    }
    for _ in 0 ..< 15 {
      if try await Self.focused(in: app, using: accessibility) == self { return true }
      try await Task.sleep(for: .milliseconds(20))
    }
    return false
  }
}
