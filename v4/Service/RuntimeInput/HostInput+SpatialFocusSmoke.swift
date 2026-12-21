#if DEBUG || WINDOW_FOCUS_VALIDATION
  import AppKit
  import ApplicationServices
  import OSLog
  import WindowFeature

  @MainActor
  package extension HostInput {
    static func smokeSpatialFocus(arguments: [String]) async {
      let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "SpatialFocusSmoke")
      guard arguments.count == 2 || arguments.count == 3, let pid = pid_t(arguments[0]), pid > 0,
            ["center", "quarter", "left", "right", "up", "down", "space-ring", "space-switch", "stack"]
              .contains(arguments[1]),
            let app = NSRunningApplication(processIdentifier: pid),
            let screen = NSScreen.main, let primary = NSScreen.screens.first,
            let allowed = fixturePIDs(arguments, pid: pid, app: app) else { return }
      guard AXIsProcessTrusted() else {
        log.notice("Accessibility trusted: false")
        return
      }

      func axFrame(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
      }
      // The first PID is the expected anchor; a focus change must not reverse the hop.
      guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }

      let session = Window.Spatial.Focus(in: allowed)
      do {
        switch arguments[1] {
        case "center":
          let focused = try await session.center(in: axFrame(screen.frame), visibleFrame: axFrame(screen.visibleFrame))
          log.notice("Center focus observed: \(focused, privacy: .public)")
        case "quarter":
          try await smokeQuarter(session, screen: screen, axFrame: axFrame, log: log)
        case "space-ring":
          try await smokeRing(session, log: log)
        case "space-switch":
          try await smokeSpaceSwitch(session, source: pid, allowed: allowed)
        case "stack":
          try await smokeStack(session, log: log)
        default:
          try await smokeDirection(arguments[1], session: session, axFrame: axFrame, log: log)
        }
      } catch {
        log.error("Spatial focus smoke failed: \(String(describing: error), privacy: .public)")
      }
    }

    private static func smokeQuarter(
      _ session: Window.Spatial.Focus, screen: NSScreen, axFrame: (CGRect) -> CGRect, log: Logger,
    ) async throws {
      for _ in 0 ..< 2 {
        let focused = try await session.quarter(.topLeft, in: axFrame(screen.frame))
        log.notice("Quarter focus observed: \(focused, privacy: .public)")
        guard focused else { return }

        try await Task.sleep(for: .milliseconds(150))
      }
    }

    private static func smokeDirection(
      _ name: String, session: Window.Spatial.Focus, axFrame: (CGRect) -> CGRect, log: Logger,
    ) async throws {
      let directions: [String: WindowFocus.DirectionalSearch.Direction] = [
        "left": .left, "right": .right, "up": .up, "down": .down,
      ]
      guard let direction = directions[name] else { return }

      let focused = try await session.directional(
        direction,
        visibleFrames: NSScreen.screens.map { axFrame($0.visibleFrame) },
      )
      log.notice("Directional focus observed: \(focused, privacy: .public)")
    }

    private static func fixturePIDs(_ arguments: [String], pid: pid_t, app: NSRunningApplication) -> Set<pid_t>? {
      let fixture = "com.zenangst.kc-next-window-fixture"
      let peer = "com.zenangst.kc-next-window-peer"
      var allowed: Set<pid_t> = [pid]
      if arguments.count == 3 {
        guard let otherPID = pid_t(arguments[2]), otherPID > 0, otherPID != pid,
              let other = NSRunningApplication(processIdentifier: otherPID),
              Set([app.bundleIdentifier, other.bundleIdentifier]) == [fixture, peer] else { return nil }

        allowed.insert(otherPID)
      } else {
        guard app.bundleIdentifier == fixture,
              !["space-ring", "space-switch", "stack"].contains(arguments[1]) else { return nil }
      }
      return allowed
    }

    private static func smokeRing(_ session: Window.Spatial.Focus, log: Logger) async throws {
      let directions: [WindowFocus.SpaceRing.Direction] = [.next, .next, .next, .previous, .previous]
      for (index, direction) in directions.enumerated() {
        let focused = try await session.cycleInCurrentSpace(direction)
        log.notice("Current-Space ring hop \(index + 1, privacy: .public) observed: \(focused, privacy: .public)")
        guard focused else { return }

        try await Task.sleep(for: .milliseconds(150))
      }
    }

    private static func smokeStack(_ session: Window.Spatial.Focus, log: Logger) async throws {
      let directions: [WindowFocus.StackCycle.Direction] = [.next, .next, .next, .previous, .next, .next, .previous]
      for (index, direction) in directions.enumerated() {
        let focused = try await session.cycleWindowStack(direction)
        log.notice("Window stack hop \(index + 1, privacy: .public) observed: \(focused, privacy: .public)")
        guard focused else { return }

        try await Task.sleep(for: .milliseconds(250))
      }
    }
  }
#endif
