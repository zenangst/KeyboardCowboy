import AccessibilitySystem
import AppKit
import Commands
import SystemFeature
import WindowFeature

@MainActor
final class ServiceWindowCommands {
  private let focus = Window.Spatial.Focus()
  private let accessibility: AccessibilitySystem.Client
  private lazy var system = SystemCommand.Executor()
  private let appCycle: WindowFocus.AppCycleExecutor

  init(appCycle: WindowFocus.AppCycleExecutor? = nil) {
    let accessibility = AccessibilitySystem.Client()
    self.accessibility = accessibility
    self.appCycle = appCycle ?? .init(using: accessibility)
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

    if kind == .moveFocusToNextWindowFront || kind == .moveFocusToPreviousWindowFront {
      guard let app else { return false }

      return try await cycleApp(app, previous: kind == .moveFocusToPreviousWindowFront)
    }

    let displays = Self.displays()
    func directional(_ direction: WindowFocus.DirectionalSearch.Direction) async throws -> Bool {
      try await focus.directional(
        direction,
        visibleFrames: displays.map(\.visibleBounds),
        mainDisplayFrame: displays.first?.bounds,
        forwardOnly: true
      )
    }
    switch kind {
    case .moveFocusToNextWindowOnLeft: return try await directional(.left)
    case .moveFocusToNextWindowOnRight: return try await directional(.right)
    case .moveFocusToNextWindowUpwards: return try await directional(.up)
    case .moveFocusToNextWindowDownwards: return try await directional(.down)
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
    case cycle(Command.WindowFocus.Kind)
    case center
    case quarter(WindowFocus.Quarter)

    init?(_ kind: Command.WindowFocus.Kind) {
      switch kind {
      case .moveFocusToNextWindow, .moveFocusToPreviousWindow,
           .moveFocusToNextWindowFront, .moveFocusToPreviousWindowFront,
           .moveFocusToNextWindowGlobal, .moveFocusToPreviousWindowGlobal:
        self = .cycle(kind)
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

    if case let .cycle(kind) = selection {
      return try await runFocus(kind, in: app)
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
    let active: @Sendable () -> Bool = { Self.isFrontmost(app) }
    return try await appCycle.execute(
      previous ? .previousWindowInApp : .nextWindowInApp,
      in: app.processIdentifier,
      launchDate: app.launchDate,
      focusedWindowID: {
        let id = try await self.focusedWindow(in: app)?.id
        RunDiagnostics.active?.record("appCycle observedWindow=\(id ?? 0)")
        return id
      },
      isAppActive: active,
    )
  }

  func runTiling(
    _ kind: Command.WindowTiling.Kind,
    in app: NSRunningApplication?,
    expectedWindowID: CGWindowID? = nil
  ) async throws -> Bool {
    switch kind {
    case .fill: return try await runManagement(.fullscreen(padding: 0), in: app, expectedWindowID: expectedWindowID)
    case .center: return try await runManagement(.center, in: app, expectedWindowID: expectedWindowID)
    default: break
    }
    guard let app, let action = WindowTiling.Action(rawValue: kind.rawValue),
          let window = try await focusedWindow(in: app),
          Window.ExecutionContext(processIdentifier: app.processIdentifier, expectedWindowID: expectedWindowID)
            .accepts(window.id)
    else { return false }

    if kind.rawValue.hasPrefix("arrange") {
      guard let display = Self.display(for: window.frame, in: Self.displays()) else { return false }

      let count = Self.inventory().count { $0.frame.intersects(display.visibleBounds) }
      if kind == .arrangeDynamicQuarters {
        let margin = count > 1 ? Self.nativeTilingMargin(for: window.frame, in: display.visibleBounds) : 0
        guard let margin else { return false }

        return try await WindowTiling.arrangeDynamicQuarters(
          in: app.processIdentifier, eligibleWindowCount: count, visibleBounds: display.visibleBounds,
          margin: margin, expectedWindowID: window.id, using: accessibility,
        ) != nil
      }
      guard let resolved = WindowTiling.resolvedAction(action, eligibleWindowCount: count) else { return false }

      return try await WindowTiling.execute(resolved, onFocusedWindow: window.id, of: app, using: accessibility)
    }
    return try await WindowTiling.execute(action, onFocusedWindow: window.id, of: app, using: accessibility)
  }

  func resizeChain(
    _ kinds: [Command.WindowManagement.Kind],
    in app: NSRunningApplication,
    windowID: CGWindowID
  ) async throws -> Bool {
    guard Self.isFrontmost(app) else { return false }

    let steps: [WindowManagement.ResizeStep] = kinds.compactMap { kind in
      switch kind {
      case let .increaseSize(distance, direction, padding, true):
        (.grow, Self.direction(direction), CGFloat(distance), CGFloat(padding))
      case let .decreaseSize(distance, direction, true):
        (.shrink, Self.direction(Self.originalShrinkEdge(direction)), CGFloat(distance), 0)
      default: nil
      }
    }
    guard steps.count == kinds.count else { return false }

    return try await WindowManagement.resizeChain(
      in: app.processIdentifier,
      windowID: windowID,
      steps: steps,
      displays: Self.displays(),
      using: accessibility
    ) != nil
  }

  func runManagement(
    _ kind: Command.WindowManagement.Kind,
    in app: NSRunningApplication?,
    expectedWindowID: CGWindowID? = nil
  ) async throws -> Bool {
    guard let app, Self.isFrontmost(app) else { return false }

    let pid = app.processIdentifier
    let displays = Self.displays()
    let frame: WindowManagement.FrameResult?
    switch kind {
    case let .fullscreen(padding):
      // Legacy Window Management fullscreen means filling the usable display, not entering a full-screen Space.
      frame = try await WindowManagement.fillFocusedWindow(
        in: pid,
        displays: displays,
        padding: CGFloat(padding),
        expectedWindowID: expectedWindowID,
        using: accessibility
      )
    case .center:
      guard case let .centered(centered, _) = try await WindowManagement.toggleFocusedWindowCenter(
        in: pid, displays: displays, expectedWindowID: expectedWindowID, using: accessibility,
      ) else { return false }

      frame = centered
    case let .move(distance, direction, padding, constrained):
      frame = try await WindowManagement.moveFocusedWindow(
        in: pid, direction: Self.direction(direction), distance: CGFloat(distance),
        constraint: constrained ? .visibleArea(displays: displays, padding: CGFloat(padding)) : .unconstrained,
        expectedWindowID: expectedWindowID,
        using: accessibility,
      )
    case let .increaseSize(distance, direction, padding, constrained):
      frame = try await WindowManagement.resizeFocusedWindow(
        in: pid, change: .grow, direction: Self.direction(direction), distance: CGFloat(distance),
        constraint: constrained ? .visibleArea(displays: displays, padding: CGFloat(padding)) : .unconstrained,
        expectedWindowID: expectedWindowID, using: accessibility,
      )
    case let .decreaseSize(distance, direction, constrained):
      // v3 names a vertical shrink by the direction the edge moves, not the edge itself.
      let edge = expectedWindowID == nil ? direction : Self.originalShrinkEdge(direction)
      frame = try await WindowManagement.resizeFocusedWindow(
        in: pid, change: .shrink, direction: Self.direction(edge), distance: CGFloat(distance),
        constraint: constrained ? .visibleArea(displays: displays) : .unconstrained,
        expectedWindowID: expectedWindowID, using: accessibility,
      )
    case let .anchor(direction, padding):
      frame = try await WindowManagement.anchorFocusedWindow(
        in: pid, direction: Self.direction(direction), displays: displays, padding: CGFloat(padding),
        expectedWindowID: expectedWindowID, using: accessibility,
      )
    case let .moveToNextDisplay(mode):
      frame = try await WindowManagement.moveFocusedWindowToNextDisplay(
        in: pid, displays: displays, mode: mode == .center ? .center : .relative,
        expectedWindowID: expectedWindowID, using: accessibility,
      )
    }
    guard let frame else { return false }

    return frame.original != frame.observed
  }

  func runTidy(
    _ command: Command.WindowTidy,
    in app: NSRunningApplication?,
    expectedWindowID: CGWindowID?
  ) async throws -> Bool {
    guard let app else { return false }

    let context = Window.ExecutionContext(processIdentifier: app.processIdentifier, expectedWindowID: expectedWindowID)
    guard let anchor = try await focusedWindow(in: app),
          context.accepts(anchor.id),
          let display = Self.display(for: anchor.frame, in: Self.displays()) else { return false }

    let rules = command.rules.compactMap { rule in
      WindowTiling.Action(rawValue: rule.tiling.rawValue).map {
        WindowTidy.Rule(bundleIdentifier: rule.bundleIdentifier, tiling: $0)
      }
    }
    let result = try await WindowTidy.runNative(.init(id: command.meta.id, rules: rules), inventory: {
      guard Self.isFrontmost(app) else { return [] }

      let windows = Self.inventory()
      guard let current = windows.first(where: { $0.id == anchor.id && $0.owner == context.processIdentifier })
      else { return [] }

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
    let bundles = Dictionary(
      NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.bundleIdentifier) },
      uniquingKeysWith: { first, _ in first }
    )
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

      return .init(
        id: id,
        owner: owner,
        frame: frame,
        bundleIdentifier: bundles[owner] ?? nil,
        ownerName: ownerName,
        alpha: alpha
      )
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

  static func originalShrinkEdge(_ direction: Command.WindowManagement.Direction) -> Command.WindowManagement
    .Direction {
    switch direction {
    case .top: .bottom
    case .bottom: .top
    default: direction
    }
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
