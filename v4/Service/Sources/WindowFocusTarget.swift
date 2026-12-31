import AccessibilitySystem
import AppKit
import OSLog
import Spaces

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

  static func isDragBackground(role: String, actions: [String]) -> Bool {
    [kAXGroupRole, kAXScrollAreaRole, "AXWebArea"].contains(role) &&
      actions.allSatisfy { $0 == kAXShowMenuAction || $0 == "AXScrollToVisible" }
  }

  static func diagnosticRole(_ role: String) -> String {
    // AX roles can be application-defined. Never log arbitrary accessibility strings.
    switch role {
    case "AXGroup", "AXScrollArea", "AXWebArea", "AXToolbar", "AXWindow", "AXButton", "AXRadioButton",
         "AXTextField", "AXTextArea", "AXStaticText", "AXLink", "AXImage", "AXTabGroup", "AXList",
         "AXSplitGroup", "AXTable", "AXCell", "AXRow", "AXUnknown", "AXPopUpButton", "AXCheckBox": role
    default: "other"
    }
  }

  @MainActor
  func dragPoint(
    in frame: CGRect,
    mode: Spaces.Navigator.DragMode,
    using accessibility: AccessibilitySystem.Client,
  ) async throws -> CGPoint? {
    typealias Failure = Spaces.Navigator.Failure
    guard let app = NSWorkspace.shared.frontmostApplication, matches(app) else { throw Failure.dragFocusChanged }
    guard frame.width >= 240, frame.height >= 48 else { throw Failure.dragWindowTooSmall }

    let point = try await accessibility.withApplication(processIdentifier: pid) { session -> CGPoint? in
      guard let window = try session.focusedWindow(),
            try session.windowIDCandidate(for: window) == id else { throw Failure.dragFocusChanged }
      guard try session.read(.subrole, of: window) == kAXStandardWindowSubrole
      else { throw Failure.dragWindowNotStandard }
      guard try session.isSettable(.position, of: window) else { throw Failure.dragWindowNotMovable }
      guard try session.frame(of: window) == frame else { throw Failure.dragFrameMismatch }

      if mode == .dock { return nil }
      return try Self.grabPoint(in: frame, gesture: mode == .gesture, window: window, session: session)
    }
    guard matches(app), app == NSWorkspace.shared.frontmostApplication,
          exists(onScreenOnly: true) else { throw Failure.dragFocusChanged }

    return point
  }

  private static func grabPoint(
    in frame: CGRect, gesture: Bool, window: AccessibilitySystem.Element, session: AccessibilitySystem.Session,
  ) throws -> CGPoint? {
    // Prefer the title bar. Only the system gesture can use a background inside the window.
    let top = frame.minY.rounded() + 12
    var rejected: [String] = []
    for y in gesture ? [top, frame.midY.rounded()] : [top] {
      for fraction in [0.5, 0.375, 0.625, 0.75] {
        let point = CGPoint(x: (frame.minX + frame.width * fraction).rounded(), y: y)
        let hit = try session.element(at: point)
        if let reason = try rejection(hit, in: window, gesture: gesture, session: session) {
          rejected.append(reason)
        } else {
          return point
        }
      }
    }
    let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "WindowDrag")
    log
      .error(
        """
        No grab point: gesture=\(gesture, privacy: .public) \
        rejected=\(rejected.joined(separator: ","), privacy: .public)
        """,
      )
    return nil
  }

  private static func rejection(
    _ hit: AccessibilitySystem.Element, in window: AccessibilitySystem.Element, gesture: Bool,
    session: AccessibilitySystem.Session,
  ) throws -> String? {
    if hit == window { return nil }
    let role = try session.read(.role, of: hit).rawValue
    let label = Self.diagnosticRole(role)
    if role != kAXToolbarRole {
      guard gesture, let actions = try? session.actionNames(on: hit) else {
        return gesture ? "\(label):unreadable" : label
      }
      guard Self.isDragBackground(role: role, actions: actions) else {
        return "\(label):disallowed"
      }
    }
    if let owner = try session.window(containing: hit) { return owner == window ? nil : "\(label):owner" }
    guard gesture else { return "\(label):owner" }

    var child = hit
    for _ in 0 ..< 6 {
      guard let parent = try session.parent(of: child) else { break }

      if parent == window { return nil }
      if try session.read(.role, of: parent) == .window { break }
      child = parent
    }
    return "\(label):owner"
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

  /// AXWindows can lag a Space transition. Refresh only reads, never a raise.
  static func readCandidates<Value>(_ read: (inout Bool) throws -> Value) throws -> Value {
    var incomplete = false
    do {
      let first = try read(&incomplete)
      guard incomplete else { return first }
    } catch let failure as AccessibilitySystem.Failure {
      guard failure.kind == .noValue || failure.kind == .invalidElement else { throw failure }
    }

    try Task.checkCancellation()
    incomplete = false
    return try read(&incomplete)
  }

  @MainActor
  func focus(
    using accessibility: AccessibilitySystem.Client, landing: ApplicationSpaceOpen.LandedFocus? = nil,
    validateLanding: () -> Bool = { true },
  ) async throws -> Bool {
    func landingIsCurrent() -> Bool {
      landing.map { validateLanding() && $0.allowsFocus(from: NSWorkspace.shared.frontmostApplication) } ?? true
    }

    guard exists(onScreenOnly: true), let app = NSRunningApplication(processIdentifier: pid),
          matches(app), !app.isHidden,
          let frontmost = NSWorkspace.shared.frontmostApplication, landingIsCurrent() else { return false }

    if frontmost == app, try await Self.focused(in: app, using: accessibility) == self {
      return landingIsCurrent()
    }

    let raised = try await accessibility.withApplication(processIdentifier: pid) { session in
      try raiseForFocus(in: app, from: frontmost, session: session, landing: landing)
    }
    guard raised, landingIsCurrent() else { return false }

    if NSWorkspace.shared.frontmostApplication != app {
      guard NSWorkspace.shared.frontmostApplication == frontmost,
            landing?.allowsFocus(from: NSWorkspace.shared.frontmostApplication) ?? true,
            app.activate(from: frontmost) else { return false }
    }
    for _ in 0 ..< 15 {
      if try await Self.focused(in: app, using: accessibility) == self {
        return landingIsCurrent()
      }
      if landing?.allowsFocus(from: NSWorkspace.shared.frontmostApplication) == false { return false }
      try await Task.sleep(for: .milliseconds(20))
    }
    return false
  }

  private func raiseForFocus(
    in app: NSRunningApplication, from frontmost: NSRunningApplication, session: AccessibilitySystem.Session,
    landing: ApplicationSpaceOpen.LandedFocus?,
  ) throws -> Bool {
    let candidate = try Self.readCandidates { incomplete -> AccessibilitySystem.Element? in
      let matches = try session.windows().filter { try session.windowIDCandidate(for: $0, matching: id) != nil }
      incomplete = matches.isEmpty
      guard matches.count == 1, let window = matches.first,
            try session.processIdentifier(of: window) == pid,
            try session.read(.subrole, of: window) != NSAccessibility.Subrole.systemDialog.rawValue
      else { return nil }

      return window
    }
    guard let window = candidate, matches(app), !app.isHidden,
          exists(onScreenOnly: true), NSWorkspace.shared.frontmostApplication == frontmost,
          landing?.allowsFocus(from: NSWorkspace.shared.frontmostApplication, submittingRaise: true) ?? true
    else { return false }

    try session.perform(.raise, on: window)
    return true
  }
}
