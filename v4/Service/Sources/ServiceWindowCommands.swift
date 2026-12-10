import AccessibilitySystem
import AppFocusFeature
import AppKit
import ApplicationCatalog
import Commands
import SystemFeature
import WindowFeature

@MainActor
final class ServiceWindowCommands {
  private enum AppFocusFailure: Error { case ambiguousApplication, targetChanged, tilingUnavailable }

  private let focus = Window.Spatial.Focus()
  private let accessibility = AccessibilitySystem.Client()
  private lazy var system = SystemCommand.Executor()
  private var appHistory: (pid: pid_t, launchDate: Date, history: WindowFocus.History)?

  func runAppFocus(
    _ command: Command.AppFocus, current: NSRunningApplication?, previousBundleID: String?,
  ) async throws -> Bool {
    let workspace = NSWorkspace.shared
    let resolved: (id: String?, url: URL?) = switch command.target {
    case .current: (current?.bundleIdentifier, current?.bundleURL)
    case .previous:
      (previousBundleID, previousBundleID.flatMap {
        NSRunningApplication.runningApplications(withBundleIdentifier: $0).first { !$0.isTerminated }?.bundleURL
      })
    case let .application(id): (id, nil)
    }
    guard let bundleID = resolved.id, Bundle.main.bundleIdentifier?.caseInsensitiveCompare(bundleID) != .orderedSame,
          let url = resolved.url ?? workspace.urlForApplication(withBundleIdentifier: bundleID) else { return false }

    func matchingApps() -> [NSRunningApplication] {
      NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    }
    func target(_ process: AppFocus.Snapshot.Process) throws -> NSRunningApplication {
      let matches = matchingApps()
      guard matches.count == 1, let app = matches.first, app.processIdentifier == process.pid,
            app.bundleIdentifier == process.bundleIdentifier else { throw AppFocusFailure.targetChanged }

      return app
    }
    guard matchingApps().count <= 1 else { throw AppFocusFailure.ambiguousApplication }

    let app = ApplicationCatalog.Application(
      bundleIdentifier: bundleID, bundleName: url.deletingPathExtension().lastPathComponent, path: url.path,
    )
    let tiling = command.tiling.flatMap { WindowTiling.Action(rawValue: $0.rawValue) }
    let executor = AppFocus.Executor(snapshot: {
      func process(_ app: NSRunningApplication) -> AppFocus.Snapshot.Process? {
        guard !app.isTerminated, let id = app.bundleIdentifier else { return nil }

        return .init(bundleIdentifier: id, pid: app.processIdentifier)
      }
      return .init(
        frontmost: workspace.frontmostApplication.flatMap(process),
        running: workspace.runningApplications.compactMap(process),
        windows: Self.inventory().map {
          .init(id: $0.id, owner: $0.owner, frame: $0.frame, ownerName: $0.ownerName, alpha: $0.alpha)
        },
        displays: tiling == .arrangeDynamicQuarters ? Self.displays().map(\.visibleBounds) : [],
        tilingMargin: tiling == .arrangeDynamicQuarters ? Self.preferredNativeTilingMargin() : 0,
      )
    }, open: { _ in
      guard matchingApps().count <= 1 else { throw AppFocusFailure.ambiguousApplication }

      _ = try await workspace.openApplication(at: url, configuration: .init())
    }, activateAll: { process in
      _ = try target(process).activate(options: .activateAllWindows)
    }, hideOtherApps: { process in
      let active = try target(process)
      guard Self.isFrontmost(active) else { throw AppFocusFailure.targetChanged }

      let pids = Set(workspace.runningApplications.map(\.processIdentifier))
      try await SystemCommand.hideAllApps(workflowApplications: [.init(application: app)], limitingTo: pids) {
        Self.isFrontmost(active)
      }
      guard Self.isFrontmost(active) else { throw AppFocusFailure.targetChanged }
    }, tile: { action, process in
      let app = try target(process)
      guard let window = try await self.focusedWindow(in: app) else { throw AppFocusFailure.targetChanged }
      guard try await WindowTiling.execute(action, onFocusedWindow: window.id, of: app, using: self.accessibility)
      else { throw AppFocusFailure.tilingUnavailable }
    })
    let request = AppFocus.Request(
      bundleIdentifier: command.bundleIdentifier, createNewWindow: command.createNewWindow ?? true,
      hideOtherApps: command.hideOtherApps ?? false, tiling: tiling,
    )
    let outcome = switch command.target {
    case .current: try await executor.run(request, catalog: [], current: app)
    case .previous: try await executor.run(request, catalog: [], previous: app)
    case .application: try await executor.run(request, catalog: [app])
    }
    if outcome == .focusChanged { throw AppFocusFailure.targetChanged }
    return outcome == .completed
  }

  func observeStageFocus(_ window: WindowFocusTarget) {
    focus.observeStageFocus(windowID: window.id, owner: window.pid)
  }

  func runFocus(_ kind: Command.WindowFocus.Kind, in app: NSRunningApplication?) async throws -> Bool {
    if kind.isStageCycle {
      guard let app else { return false }

      return try await focus.cycleInCurrentStage(kind == .moveFocusToNextWindow ? .next : .previous, from: app)
    }
    if let cycle = kind.cycleAction {
      return switch cycle {
      case .nextInStack: try await focus.cycleWindowStack(.next)
      case .previousInStack: try await focus.cycleWindowStack(.previous)
      case .nextInSpace: try await focus.cycleInCurrentSpace(.next)
      case .previousInSpace: try await focus.cycleInCurrentSpace(.previous)
      }
    }

    let displays = Self.displays()
    func directional(_ direction: WindowFocus.DirectionalSearch.Direction) async throws -> Bool {
      try await focus.directional(direction, visibleFrames: displays.map(\.visibleBounds),
                                  mainDisplayFrame: displays.first?.bounds, forwardOnly: true)
    }
    switch kind {
    case .moveFocusToNextWindowOnLeft: return try await directional(.left)
    case .moveFocusToNextWindowOnRight: return try await directional(.right)
    case .moveFocusToNextWindowUpwards: return try await directional(.up)
    case .moveFocusToNextWindowDownwards: return try await directional(.down)
    case .moveFocusToNextWindowFront, .moveFocusToPreviousWindowFront:
      guard let app else { return false }

      return try await cycleApp(app, previous: kind == .moveFocusToPreviousWindowFront)
    default: break
    }

    guard let app, let window = try await focusedWindow(in: app),
          let display = Self.display(for: window.frame, in: displays) else { return false }

    return switch kind {
    case .moveFocusToNextWindowCenter: try await focus.center(in: display.bounds, visibleFrame: display.visibleBounds)
    case .moveFocusToNextWindowUpperLeftQuarter: try await focus.quarter(.topLeft, in: display.bounds)
    case .moveFocusToNextWindowUpperRightQuarter: try await focus.quarter(.topRight, in: display.bounds)
    case .moveFocusToNextWindowLowerLeftQuarter: try await focus.quarter(.bottomLeft, in: display.bounds)
    case .moveFocusToNextWindowLowerRightQuarter: try await focus.quarter(.bottomRight, in: display.bounds)
    default: false
    }
  }

  enum SavedFocus: Equatable {
    case cycle(WindowFocus.SpaceRing.Direction, WindowFocus.SavedScope)
    case center
    case quarter(WindowFocus.Quarter)

    init?(_ kind: Command.WindowFocus.Kind) {
      switch kind {
      case .moveFocusToNextWindow: self = .cycle(.next, .stage)
      case .moveFocusToPreviousWindow: self = .cycle(.previous, .stage)
      case .moveFocusToNextWindowFront: self = .cycle(.next, .app)
      case .moveFocusToPreviousWindowFront: self = .cycle(.previous, .app)
      case .moveFocusToNextWindowGlobal: self = .cycle(.next, .space)
      case .moveFocusToPreviousWindowGlobal: self = .cycle(.previous, .space)
      case .moveFocusToNextWindowCenter: self = .center
      case .moveFocusToNextWindowUpperLeftQuarter: self = .quarter(.topLeft)
      case .moveFocusToNextWindowUpperRightQuarter: self = .quarter(.topRight)
      case .moveFocusToNextWindowLowerLeftQuarter: self = .quarter(.bottomLeft)
      case .moveFocusToNextWindowLowerRightQuarter: self = .quarter(.bottomRight)
      default: return nil
      }
    }
  }

  func runOriginalWindowFocus(_ selection: SavedFocus, from app: NSRunningApplication) async throws -> Bool {
    guard Self.isFrontmost(app) else { return false }

    if case let .cycle(direction, scope) = selection {
      return try await focus.cycleSavedWindows(direction, scope: scope, from: app)
    }
    guard let screen = NSScreen.main, let index = NSScreen.screens.firstIndex(of: screen),
          let display = Self.displays().dropFirst(index).first else { return false }

    let spacing = max(0, Self.preferredNativeTilingMargin())
    return switch selection {
    case .center: try await focus.center(in: display.bounds, visibleFrame: display.visibleBounds, spacing: spacing)
    case let .quarter(quarter): try await focus.quarter(quarter, in: display.bounds, spacing: spacing)
    case .cycle: false
    }
  }

  private func cycleApp(_ app: NSRunningApplication, previous: Bool) async throws -> Bool {
    guard let before = try await focusedWindow(in: app), let launchDate = app.launchDate else {
      appHistory = nil
      return false
    }

    let pid = app.processIdentifier
    let active: @Sendable () -> Bool = { Self.isFrontmost(app) }
    let history = appHistory.flatMap { $0.pid == pid && $0.launchDate == launchDate ? $0.history : nil }
    let changed = if previous {
      try await WindowFocus.previousWindow(in: pid, history: history, using: accessibility, isAppActive: active)
    } else {
      try await WindowFocus.nextWindow(in: pid, using: accessibility, isAppActive: active)
    }
    if changed, let after = try await focusedWindow(in: app), after.id != before.id {
      appHistory = (pid, launchDate, .init(processIdentifier: pid, current: after.id, previous: before.id))
    }
    return changed
  }

  func runTiling(_ kind: Command.WindowTiling.Kind, in app: NSRunningApplication?) async throws -> Bool {
    switch kind {
    case .fill: return try await runManagement(.fullscreen(padding: 0), in: app)
    case .center: return try await runManagement(.center, in: app)
    default: break
    }
    guard let app, let action = WindowTiling.Action(rawValue: kind.rawValue),
          let window = try await focusedWindow(in: app) else { return false }

    if kind.rawValue.hasPrefix("arrange") {
      guard let display = Self.display(for: window.frame, in: Self.displays()) else { return false }

      let count = Self.inventory().count { $0.frame.intersects(display.visibleBounds) }
      if kind == .arrangeDynamicQuarters {
        let margin = count > 1 ? Self.nativeTilingMargin(for: window.frame, in: display.visibleBounds) : 0
        guard let margin else { return false }

        return try await WindowTiling.arrangeDynamicQuarters(
          in: app.processIdentifier, eligibleWindowCount: count, visibleBounds: display.visibleBounds,
          margin: margin, using: accessibility,
        ) != nil
      }
      guard let resolved = WindowTiling.resolvedAction(action, eligibleWindowCount: count) else { return false }

      return try await WindowTiling.execute(resolved, onFocusedWindow: window.id, of: app, using: accessibility)
    }
    return try await WindowTiling.execute(action, onFocusedWindow: window.id, of: app, using: accessibility)
  }

  func runManagement(_ kind: Command.WindowManagement.Kind, in app: NSRunningApplication?) async throws -> Bool {
    guard let app, Self.isFrontmost(app) else { return false }

    let pid = app.processIdentifier
    let displays = Self.displays()
    let frame: WindowManagement.FrameResult?
    switch kind {
    case let .fullscreen(padding):
      // Legacy Window Management fullscreen means filling the usable display, not entering a full-screen Space.
      frame = try await WindowManagement.fillFocusedWindow(in: pid, displays: displays, padding: CGFloat(padding),
                                                           using: accessibility)
    case .center:
      guard case let .centered(centered, _) = try await WindowManagement.toggleFocusedWindowCenter(
        in: pid, displays: displays, using: accessibility,
      ) else { return false }

      frame = centered
    case let .move(distance, direction, padding, constrained):
      frame = try await WindowManagement.moveFocusedWindow(
        in: pid, direction: Self.direction(direction), distance: CGFloat(distance),
        constraint: constrained ? .visibleArea(displays: displays, padding: CGFloat(padding)) : .unconstrained,
        using: accessibility,
      )
    case let .increaseSize(distance, direction, padding, constrained):
      frame = try await WindowManagement.resizeFocusedWindow(
        in: pid, change: .grow, direction: Self.direction(direction), distance: CGFloat(distance),
        constraint: constrained ? .visibleArea(displays: displays, padding: CGFloat(padding)) : .unconstrained,
        using: accessibility,
      )
    case let .decreaseSize(distance, direction, constrained):
      frame = try await WindowManagement.resizeFocusedWindow(
        in: pid, change: .shrink, direction: Self.direction(direction), distance: CGFloat(distance),
        constraint: constrained ? .visibleArea(displays: displays) : .unconstrained, using: accessibility,
      )
    case let .anchor(direction, padding):
      frame = try await WindowManagement.anchorFocusedWindow(
        in: pid, direction: Self.direction(direction), displays: displays, padding: CGFloat(padding), using: accessibility,
      )
    case let .moveToNextDisplay(mode):
      frame = try await WindowManagement.moveFocusedWindowToNextDisplay(
        in: pid, displays: displays, mode: mode == .center ? .center : .relative, using: accessibility,
      )
    }
    guard let frame else { return false }

    return frame.original != frame.observed
  }

  func runTidy(_ command: Command.WindowTidy, in app: NSRunningApplication?) async throws -> Bool {
    guard let app, let anchor = try await focusedWindow(in: app),
          let display = Self.display(for: anchor.frame, in: Self.displays()) else { return false }

    let rules = command.rules.compactMap { rule in
      WindowTiling.Action(rawValue: rule.tiling.rawValue).map {
        WindowTidy.Rule(bundleIdentifier: rule.bundleIdentifier, tiling: $0)
      }
    }
    let result = try await WindowTidy.runNative(.init(id: command.meta.id, rules: rules), inventory: {
      guard Self.isFrontmost(app) else { return [] }

      let windows = Self.inventory()
      guard let current = windows.first(where: { $0.id == anchor.id && $0.owner == anchor.owner }) else { return [] }

      return [current] + windows.filter { $0.id != anchor.id }
    }, visibleFrame: display.visibleBounds, using: accessibility)
    return !result.applied.isEmpty
  }

  func runBulk(_ kind: Command.WindowSystem.Kind) async throws -> Bool {
    let action: SystemCommand.Action = switch kind {
    case .fillAllOpenWindows: .fillAllOpenWindows
    case .minimizeAllOpenWindows: .minimizeAllOpenWindows
    }
    return try await runSystem(action) == .invoked
  }

  func runSystem(_ action: SystemCommand.Action) async throws -> SystemCommand.Completion {
    try await system.run(action)
  }

  private func focusedWindow(in app: NSRunningApplication) async throws -> WindowTidy.Window? {
    let pid = app.processIdentifier
    guard pid > 0, pid != getpid(), Self.isFrontmost(app) else { return nil }

    let id = try await accessibility.withApplication(processIdentifier: pid) { session -> CGWindowID? in
      guard let window = try session.focusedWindow() else { return nil }

      return try session.windowIDCandidate(for: window)
    }
    guard let id, Self.isFrontmost(app) else { return nil }

    return Self.inventory().first { $0.id == id && $0.owner == pid }
  }

  private nonisolated static func isFrontmost(_ app: NSRunningApplication) -> Bool {
    NSWorkspace.shared.frontmostApplication?.isEqual(app) == true
  }

  private static func inventory() -> [WindowTidy.Window] {
    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    let bundles = Dictionary(NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.bundleIdentifier) },
                             uniquingKeysWith: { first, _ in first })
    return rows.compactMap { row in
      let ownerName = row[kCGWindowOwnerName as String] as? String ?? ""
      guard row[kCGWindowLayer as String] as? Int == 0,
            !["WindowManager", "Window Server", "borders"].contains(ownerName),
            let id = row[kCGWindowNumber as String] as? CGWindowID,
            let owner = row[kCGWindowOwnerPID as String] as? pid_t, owner != getpid(),
            let alpha = row[kCGWindowAlpha as String] as? Double, alpha > 0,
            let bounds = row[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), frame.width > 0, frame.height > 0
      else { return nil }

      return .init(id: id, owner: owner, frame: frame, bundleIdentifier: bundles[owner] ?? nil,
                   ownerName: ownerName, alpha: alpha)
    }
  }

  private static func nativeTilingMargin(for frame: CGRect, in visible: CGRect) -> CGFloat? {
    nativeTilingMargin(for: frame, in: visible, preferred: preferredNativeTilingMargin())
  }

  private static func preferredNativeTilingMargin() -> CGFloat {
    let settings = UserDefaults(suiteName: "com.apple.WindowManager")
    return if settings?.bool(forKey: "EnableTiledWindowMargins") == true {
      (settings?.object(forKey: "TiledWindowSpacing") as? NSNumber).map { CGFloat($0.doubleValue) } ?? 8
    } else {
      0
    }
  }

  static func nativeTilingMargin(for frame: CGRect, in visible: CGRect, preferred: CGFloat) -> CGFloat? {
    // Native windows can retain old geometry or use the system's eight-point
    // inset independently of the stored spacing value. Require an exact tile.
    [preferred, 0, 8].first {
      WindowTiling.classify(frame, in: visible, margin: $0) != nil
    }
  }

  private static func displays() -> [WindowManagement.Display] {
    let screens = NSScreen.screens
    guard let primary = screens.first else { return [] }

    func ax(_ frame: CGRect) -> CGRect {
      CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }
    return screens.map { .init(bounds: ax($0.frame), visibleBounds: ax($0.visibleFrame)) }
  }

  private static func display(for frame: CGRect, in displays: [WindowManagement.Display]) -> WindowManagement.Display? {
    func overlap(_ display: WindowManagement.Display) -> CGFloat {
      let area = display.bounds.intersection(frame)
      return area.isNull ? 0 : area.width * area.height
    }
    guard let display = displays.max(by: { overlap($0) < overlap($1) }), overlap(display) > 0 else { return nil }

    return display
  }

  private static func direction(_ value: Command.WindowManagement.Direction) -> WindowManagement.Direction {
    switch value {
    case .topLeading: .topLeading
    case .top: .top
    case .topTrailing: .topTrailing
    case .leading: .leading
    case .trailing: .trailing
    case .bottomLeading: .bottomLeading
    case .bottom: .bottom
    case .bottomTrailing: .bottomTrailing
    }
  }
}
