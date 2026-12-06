import AccessibilitySystem
import AppKit
import ApplicationServices
import ServiceIPC
import Spaces

@MainActor
enum WindowQuery {
  struct MembershipTarget: Equatable {
    let displayIdentifier: String
    let displayID: UInt32?
    let spaceIDs: Set<UInt64>
  }

  static func query(_ selector: ServiceIPC.WindowSelector) async throws(ServiceIPC.Failure) -> ServiceIPC.WindowList {
    switch selector {
    case .id(let id):
      try window(id, in: await list(.all))
    case .display(let id):
      try await windows(on: .display(id))
    case .space(let id):
      try await windows(on: .id(id))
    }
  }

  private static func windows(on selector: ServiceIPC.SpaceSelector) async throws(ServiceIPC.Failure) -> ServiceIPC.WindowList {
    let target = try membershipTarget(for: selector, in: Spaces.inventory())
    let inventory = try await list(.all)
    // The focus lookup can suspend before the window inventory and membership reads.
    guard (try? membershipTarget(for: selector, in: Spaces.inventory())) == target
    else { throw .queryMembershipUnavailable }

    return try windows(in: inventory, matching: target.spaceIDs)
  }

  nonisolated static func membershipTarget(
    for selector: ServiceIPC.SpaceSelector, in inventory: Spaces.Inventory,
  ) throws(ServiceIPC.Failure) -> MembershipTarget {
    let selection = try InventoryQuery.spaces(selector, in: inventory)
    guard let group = selection.groups.first else { throw .queryMembershipUnavailable }

    let ids = Set(group.spaces.map(\.id))
    let occurrences = inventory.spaceGroups?.flatMap { group in
      group.spaces.filter { ids.contains($0.id) }
    }
    guard occurrences?.count == ids.count else { throw .queryMembershipUnavailable }

    return .init(displayIdentifier: group.displayIdentifier, displayID: group.displayID, spaceIDs: ids)
  }

  nonisolated static func window(
    _ id: UInt32, in inventory: ServiceIPC.WindowList,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.WindowList {
    let matches = inventory.windows.filter { $0.id == id }
    guard !matches.isEmpty else { throw .queryTargetNotFound }
    guard matches.count == 1 else { throw .queryMembershipUnavailable }

    return .init(windows: matches, focusedWindowID: inventory.focusedWindowID == id ? id : nil)
  }

  nonisolated static func windows(
    in inventory: ServiceIPC.WindowList, matching spaceIDs: Set<UInt64>,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.WindowList {
    guard !spaceIDs.isEmpty else { return .init(windows: [], focusedWindowID: nil) }

    var matches: [ServiceIPC.WindowList.Row] = []
    for window in inventory.windows {
      guard let membership = window.spaceIDs else { throw .queryMembershipUnavailable }
      if !spaceIDs.isDisjoint(with: membership) { matches.append(window) }
    }
    let focus = inventory.focusedWindowID
    return .init(windows: matches, focusedWindowID: matches.contains { $0.id == focus } ? focus : nil)
  }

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
            let frame = frame(from: row[kCGWindowBounds as String])
      else { return nil }

      let isOnScreen = scope != .all || row[kCGWindowIsOnscreen as String] as? Bool == true
      if scope == .focused, id != focus || pid != frontmost?.processIdentifier || !isOnScreen { return nil }
      return .init(id: id, pid: pid, app: app, bundleID: bundles[pid] ?? nil, layer: layer, isOnScreen: isOnScreen,
                    frame: frame, spaceIDs: Spaces.windowSpaceIDs(id))
    }
    return .init(windows: rows, focusedWindowID: rows.first {
      $0.id == focus && $0.pid == frontmost?.processIdentifier && $0.isOnScreen
    }?.id)
  }

  nonisolated static func frame(
    from value: Any?, requiringNonnegativeDimensions: Bool = false,
  ) -> ServiceIPC.WindowList.Row.Frame? {
    guard let bounds = value as? NSDictionary,
          let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
          !requiringNonnegativeDimensions || (frame.size.width >= 0 && frame.size.height >= 0),
          [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite)
    else { return nil }

    return .init(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height)
  }

  private static func focusedID(in pid: pid_t) async throws -> CGWindowID? {
    try await AccessibilitySystem.Client().withApplication(processIdentifier: pid) { session in
      guard let window = try session.focusedWindow() else { return nil }

      return try session.windowIDCandidate(for: window)
    }
  }
}
