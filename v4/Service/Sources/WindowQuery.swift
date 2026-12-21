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

  struct FrontmostApplication {
    let processIdentifier: pid_t
    let launchDate: Date?
    let isTerminated: Bool
    var native: NSRunningApplication?

    static func observe() -> Self? {
      guard let app = NSWorkspace.shared.frontmostApplication else { return nil }

      return .init(
        processIdentifier: app.processIdentifier,
        launchDate: app.launchDate,
        isTerminated: app.isTerminated,
        native: app,
      )
    }

    func representsSameApplication(as other: Self?) -> Bool {
      guard let other else { return false }

      return processIdentifier == other.processIdentifier && native == other.native
    }
  }

  @MainActor
  struct Sources {
    var nativeRows: (CGWindowListOption) -> [[String: Any]]?
    var isAccessibilityTrusted: () -> Bool
    var spaceIDs: @MainActor (CGWindowID) -> [UInt64]?
    var frontmostApplication: @MainActor () -> FrontmostApplication? = FrontmostApplication.observe
    var focusedID: @MainActor (pid_t) async throws -> CGWindowID? = WindowQuery.focusedID(in:)

    static let live = Self(
      nativeRows: { CGWindowListCopyWindowInfo($0, kCGNullWindowID) as? [[String: Any]] },
      isAccessibilityTrusted: AXIsProcessTrusted,
      spaceIDs: Spaces.windowSpaceIDs,
    )
  }

  static func query(_ selector: ServiceIPC.WindowSelector) async throws(ServiceIPC.Failure) -> ServiceIPC.WindowList {
    switch selector {
    case let .id(id):
      try await window(id, in: list(.all))
    case let .display(id):
      try await windows(on: .display(id))
    case let .space(id):
      try await windows(on: .id(id))
    }
  }

  static func windows(
    on selector: ServiceIPC.SpaceSelector, includeFocus: Bool = true,
    inventory: @MainActor () -> Spaces.Inventory = Spaces.inventory, using sources: Sources = .live,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.WindowList {
    let target = try membershipTarget(for: selector, in: inventory())
    let windows = try await list(.all, includeFocus: includeFocus, using: sources)
    // Recheck topology across the window inventory and membership reads.
    guard (try? membershipTarget(for: selector, in: inventory())) == target
    else { throw .queryMembershipUnavailable }

    return try self.windows(in: windows, matching: target.spaceIDs)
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

  static func current(using sources: Sources = .live) async throws(ServiceIPC.Failure) -> ServiceIPC.WindowList {
    let snapshot = try await listSnapshot(.focused, includeFocus: true, using: sources)
    let selection = try current(in: snapshot.list)
    guard let frontmost = snapshot.frontmost, let id = selection.focusedWindowID else {
      throw .queryCurrentUnavailable
    }

    func isStillFrontmost() -> Bool {
      guard let observed = sources.frontmostApplication(), frontmost.representsSameApplication(as: observed),
            !frontmost.isTerminated, !observed.isTerminated else { return false }

      return frontmost.launchDate == nil || observed.launchDate == frontmost.launchDate
    }

    // Focus can move between windows while the frontmost application stays the same.
    guard isStillFrontmost(), await (try? sources.focusedID(frontmost.processIdentifier)) == id,
          isStillFrontmost() else { throw .queryCurrentUnavailable }

    return selection
  }

  static func mouse(
    using sources: Sources = .live,
    pointer: () -> CGPoint? = { CGEvent(source: nil)?.location },
    hit: (CGPoint) async throws -> (id: CGWindowID?, pid: pid_t)? = { point in
      try await AccessibilitySystem.Client().withElement(at: point) { try $0.windowIdentity() }
    },
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.WindowList {
    guard sources.isAccessibilityTrusted() else { throw .accessibilityRequired }
    guard let point = pointer(), point.x.isFinite, point.y.isFinite else { throw .queryPointerUnavailable }

    let identity: (id: CGWindowID?, pid: pid_t)?
    do {
      identity = try await hit(point)
    } catch {
      throw .queryPointerUnavailable
    }
    guard let identity else { throw .queryTargetNotFound }
    guard let id = identity.id, id != 0, identity.pid > 0 else { throw .queryPointerUnavailable }
    guard let inventory = sources.nativeRows([.optionOnScreenOnly, .excludeDesktopElements]) else {
      throw .windowQueryFailed
    }

    let matches = inventory.filter { $0[kCGWindowNumber as String] as? CGWindowID == id }
    guard let row = matches.first, matches.count == 1, row[kCGWindowOwnerPID as String] as? pid_t == identity.pid,
          let window = windowRow(
            row,
            identity: (id, identity.pid),
            isOnScreen: true,
            bundleID: NSRunningApplication(processIdentifier: identity.pid)?.bundleIdentifier,
            spaceIDs: sources.spaceIDs,
          ) else { throw .queryPointerUnavailable }

    return .init(windows: [window], focusedWindowID: nil)
  }

  nonisolated static func current(
    in inventory: ServiceIPC.WindowList,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.WindowList {
    guard let id = inventory.focusedWindowID, id != 0,
          inventory.windows.count == 1, inventory.windows.first?.id == id
    else {
      throw .queryCurrentUnavailable
    }

    return inventory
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

  static func list(
    _ scope: ServiceIPC.WindowScope, includeFocus: Bool = true, using sources: Sources = .live,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.WindowList {
    try await listSnapshot(scope, includeFocus: includeFocus, using: sources).list
  }

  private static func listSnapshot(
    _ scope: ServiceIPC.WindowScope, includeFocus: Bool, using sources: Sources,
  ) async throws(ServiceIPC.Failure) -> (list: ServiceIPC.WindowList, frontmost: FrontmostApplication?) {
    let readFocus = scope == .focused || includeFocus
    let trusted = readFocus && sources.isAccessibilityTrusted()
    if scope == .focused, !trusted { throw .accessibilityRequired }

    let frontmost = readFocus ? sources.frontmostApplication() : nil
    let candidate = if trusted, let frontmost {
      try? await sources.focusedID(frontmost.processIdentifier)
    } else {
      nil as CGWindowID?
    }
    let options: CGWindowListOption = [scope == .all ? .optionAll : .optionOnScreenOnly, .excludeDesktopElements]
    guard let inventory = sources.nativeRows(options) else {
      throw .windowQueryFailed
    }

    let focus = candidate.flatMap { id -> CGWindowID? in
      guard let frontmost, frontmost.representsSameApplication(as: sources.frontmostApplication()),
            inventory.filter({ $0[kCGWindowNumber as String] as? CGWindowID == id }).count == 1 else { return nil }

      return id
    }
    let apps = NSWorkspace.shared.runningApplications
    let bundles = Dictionary(
      apps.map { ($0.processIdentifier, $0.bundleIdentifier) },
      uniquingKeysWith: { first, _ in first },
    )
    let rows: [ServiceIPC.WindowList.Row] = inventory.compactMap { row in
      guard let id = row[kCGWindowNumber as String] as? CGWindowID, id != 0,
            let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid > 0 else { return nil }

      let isOnScreen = scope != .all || row[kCGWindowIsOnscreen as String] as? Bool == true
      if scope == .focused, id != focus || pid != frontmost?.processIdentifier || !isOnScreen { return nil }
      return windowRow(
        row,
        identity: (id, pid),
        isOnScreen: isOnScreen,
        bundleID: bundles[pid] ?? nil,
        spaceIDs: sources.spaceIDs,
      )
    }
    let list = ServiceIPC.WindowList(windows: rows, focusedWindowID: rows.first {
      $0.id == focus && $0.pid == frontmost?.processIdentifier && $0.isOnScreen
    }?.id)
    return (list, frontmost)
  }

  private static func windowRow(
    _ row: [String: Any], identity: (CGWindowID, pid_t), isOnScreen: Bool, bundleID: String?,
    spaceIDs: (CGWindowID) -> [UInt64]?,
  ) -> ServiceIPC.WindowList.Row? {
    let (id, pid) = identity
    guard let app = row[kCGWindowOwnerName as String] as? String,
          let layer = row[kCGWindowLayer as String] as? Int,
          let frame = frame(from: row[kCGWindowBounds as String]) else { return nil }

    return .init(
      id: id,
      pid: pid,
      app: app,
      bundleID: bundleID,
      layer: layer,
      isOnScreen: isOnScreen,
      frame: frame,
      spaceIDs: spaceIDs(id),
    )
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
