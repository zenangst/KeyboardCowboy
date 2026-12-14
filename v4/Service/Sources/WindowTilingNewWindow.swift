import AccessibilitySystem
import AppKit
import Commands
import HostInput
import MachPortSystem
import WindowFeature

@MainActor
enum WindowTilingNewWindow {
  struct Snapshot {
    let pid: pid_t
    let launchDate: Date?
    let windows: Set<CGWindowID>
    let focused: CGWindowID
  }

  static func openAndTile(
    _ sequence: Command.KeyboardSequence, _ action: WindowTiling.Action, in app: NSRunningApplication,
    delivery: HostInput.KeystrokeDelivery, accessibility: AccessibilitySystem.Client, poster: MachPortSystem.KeyboardEventPoster,
  ) async throws -> Bool {
    guard let before = try await snapshot(of: app, using: accessibility) else { return false }

    return try await openAndTile(before: before, dispatch: {
      try await HostInput.postKeyboardSequence(sequence, delivery: delivery, to: app, using: poster)
    }, read: {
      try await snapshot(of: app, using: accessibility)
    }, tile: { id in
      guard app.launchDate == before.launchDate, !app.isTerminated,
            let focused = try await WindowFocusTarget.focused(in: app, using: accessibility),
            focused.id == id, focused.launchDate == before.launchDate else { return false }

      return try await WindowTiling.execute(action, onFocusedWindow: id, of: app, using: accessibility)
    })
  }

  static func openAndTile(
    before: Snapshot, dispatch: () async throws -> Bool, read: () async throws -> Snapshot?,
    interval: Duration = .milliseconds(50), attempts: Int = 40, tile: (CGWindowID) async throws -> Bool,
  ) async throws -> Bool {
    guard attempts > 0, let launchDate = before.launchDate, before.windows.contains(before.focused),
          !Task.isCancelled, try await dispatch() else { return false }

    for attempt in 0 ..< attempts {
      guard !Task.isCancelled, let current = try await read(),
            current.pid == before.pid, current.launchDate == launchDate else { return false }

      let new = current.windows.subtracting(before.windows)
      guard new.count <= 1 else { return false }

      if let id = new.first {
        guard current.focused == id, !Task.isCancelled, let recheck = try await read(),
              recheck.pid == before.pid, recheck.launchDate == launchDate, recheck.focused == id,
              recheck.windows.subtracting(before.windows) == [id], !Task.isCancelled else { return false }

        return try await tile(id)
      }
      if attempt < attempts - 1 { try await Task.sleep(for: interval) }
    }
    return false
  }

  private static func snapshot(of app: NSRunningApplication, using accessibility: AccessibilitySystem.Client) async throws -> Snapshot? {
    guard let launchDate = app.launchDate, let focused = try await WindowFocusTarget.focused(in: app, using: accessibility),
          focused.launchDate == launchDate,
          let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }

    let ids = Set(rows.compactMap { row -> CGWindowID? in
      guard row[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
            row[kCGWindowLayer as String] as? Int == 0 else { return nil }

      return row[kCGWindowNumber as String] as? CGWindowID
    })
    guard ids.contains(focused.id) else { return nil }

    return .init(pid: app.processIdentifier, launchDate: launchDate, windows: ids, focused: focused.id)
  }
}
