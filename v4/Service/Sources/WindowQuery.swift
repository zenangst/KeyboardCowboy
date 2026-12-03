import AccessibilitySystem
import AppKit
import ApplicationServices
import ServiceIPC
import Spaces

@MainActor
enum WindowQuery {
  static func list(_ scope: ServiceIPC.WindowScope) async throws(ServiceIPC.Failure) -> ServiceIPC.WindowList {
    let trusted = AXIsProcessTrusted()
    if scope == .focused, !trusted { throw .accessibilityRequired }

    let frontmost = NSWorkspace.shared.frontmostApplication
    let candidate = if trusted, let frontmost {
      try? await focusedID(in: frontmost.processIdentifier)
    } else {
      nil as CGWindowID?
    }
    let options: CGWindowListOption = [scope == .all ? .optionAll : .optionOnScreenOnly, .excludeDesktopElements]
    guard let inventory = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
      throw .windowQueryFailed
    }

    let focus = if let candidate, let frontmost, NSWorkspace.shared.frontmostApplication == frontmost,
                   inventory.filter({ $0[kCGWindowNumber as String] as? CGWindowID == candidate }).count == 1 {
      candidate
    } else {
      nil as CGWindowID?
    }
    let apps = NSWorkspace.shared.runningApplications
    let bundles = Dictionary(apps.map { ($0.processIdentifier, $0.bundleIdentifier) }, uniquingKeysWith: { first, _ in first })
    let rows: [ServiceIPC.WindowList.Row] = inventory.compactMap { row in
      guard let id = row[kCGWindowNumber as String] as? CGWindowID, id != 0,
            let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid > 0,
            let app = row[kCGWindowOwnerName as String] as? String,
            let layer = row[kCGWindowLayer as String] as? Int,
            let bounds = row[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
            [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite)
      else { return nil }

      let isOnScreen = scope != .all || row[kCGWindowIsOnscreen as String] as? Bool == true
      if scope == .focused, id != focus || pid != frontmost?.processIdentifier || !isOnScreen { return nil }
      return .init(id: id, pid: pid, app: app, bundleID: bundles[pid] ?? nil, layer: layer, isOnScreen: isOnScreen,
                   frame: .init(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height),
                   spaceIDs: Spaces.windowSpaceIDs(id))
    }
    return .init(windows: rows, focusedWindowID: rows.first {
      $0.id == focus && $0.pid == frontmost?.processIdentifier && $0.isOnScreen
    }?.id)
  }

  private static func focusedID(in pid: pid_t) async throws -> CGWindowID? {
    try await AccessibilitySystem.Client().withApplication(processIdentifier: pid) { session in
      guard let window = try session.focusedWindow() else { return nil }

      return try session.windowIDCandidate(for: window)
    }
  }
}
