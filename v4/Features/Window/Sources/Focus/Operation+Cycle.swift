import AccessibilitySystem
import CoreGraphics
import Darwin
#if DEBUG || WINDOW_FOCUS_VALIDATION
  import OSLog
#endif

extension Operation {
  struct Cycle: Sendable {
    enum Direction: Sendable {
      case next
      case previous(WindowFocus.History?)
    }

    let accessibility: AccessibilitySystem.Client
  }
}

extension Operation.Cycle {
  func callAsFunction(
    _ direction: Direction,
    in processIdentifier: pid_t,
    isAppActive: @escaping @Sendable () -> Bool,
  ) async throws -> Bool {
    let trace: @Sendable (String) -> Void
    #if DEBUG || WINDOW_FOCUS_VALIDATION
      let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "WindowFocusSmoke")
      trace = { log.notice("Cycle PID \(processIdentifier, privacy: .public): \($0, privacy: .public)") }
    #else
      trace = { _ in }
    #endif
    // AX can execute a same-process action inline on this off-main worker.
    guard processIdentifier > 0, processIdentifier != getpid(), isAppActive() else {
      trace("skipped: invalid or inactive target PID")
      return false
    }

    let selection = try await accessibility.withApplication(processIdentifier: processIdentifier) { session in
      try Self.run(
        direction,
        in: processIdentifier,
        isAppActive: isAppActive,
        inventory: Inventory(focusedWindow: session.focusedWindow,
                             windows: session.windows,
                             candidates: { try $0.map { try session.windowIDCandidate(for: $0) } },
                             onScreenOwners: Self.onScreenOwners),
        raise: { try session.perform(.raise, on: $0) },
        trace: trace,
      )
    }
    guard let selection else { return false }

    let observed = try await Self.observeFocus(
      from: selection.source, to: selection.target,
      isCurrent: { isAppActive() && Self.onScreenOwners()?[selection.target] == [processIdentifier] },
      focusedID: {
        try await accessibility.withApplication(processIdentifier: processIdentifier) { session in
          guard let window = try session.focusedWindow() else { return nil }

          return try session.windowIDCandidate(for: window)
        }
      },
    )
    trace("focus observed on \(selection.target): \(observed)")
    return observed
  }

  /// Waits briefly for AX focus to catch up without raising again or retargeting.
  static func observeFocus(
    from source: CGWindowID, to target: CGWindowID, isCurrent: () -> Bool,
    focusedID: () async throws -> CGWindowID?,
    wait: () async throws -> Void = { try await Task.sleep(for: .milliseconds(40)) },
  ) async throws -> Bool {
    for attempt in 0 ... 4 {
      try Task.checkCancellation()
      guard isCurrent() else { return false }

      let actual = try await focusedID()
      try Task.checkCancellation()
      guard isCurrent() else { return false }

      if actual == target { return true }
      if let actual, actual != source { return false }
      if attempt < 4 { try await wait() }
    }
    return false
  }

  struct Inventory<Window> {
    let focusedWindow: () throws -> Window?
    let windows: () throws -> [Window]
    let candidates: ([Window]) throws -> [CGWindowID?]?
    let onScreenOwners: () -> [CGWindowID: Set<pid_t>]?

    func staleReason(
      focused: Window, id: CGWindowID, target: (id: CGWindowID, window: Window), pid: pid_t,
    ) throws -> String? where Window: Equatable {
      guard try focusedWindow() == focused else { return "AX focus changed before raise" }
      guard try candidates([focused, target.window]) == [id, target.id] else {
        return "AX window ID association changed before raise"
      }
      guard let fresh = onScreenOwners(), fresh[id] == [pid], fresh[target.id] == [pid] else {
        return "focused or target ID no longer verified on-screen"
      }

      return nil
    }
  }

  static func run<Window: Equatable>(
    _ direction: Direction, in pid: pid_t, isAppActive: () -> Bool, inventory: Inventory<Window>,
    raise: (Window) throws -> Void, trace: (String) -> Void = { _ in },
  ) throws -> (source: CGWindowID, target: CGWindowID)? {
    func skip(_ reason: String) -> (source: CGWindowID, target: CGWindowID)? {
      trace("skipped: \(reason)")
      return nil
    }

    guard let focused = try inventory.focusedWindow() else { return skip("no AX focused window") }

    let windows = try inventory.windows()
    guard let focusedIndex = windows.firstIndex(of: focused) else {
      return skip("AX focused window missing from AXWindows (\(windows.count) windows)")
    }
    guard let ids = try inventory.candidates(windows), ids.count == windows.count else {
      return skip("AX window ID lookup unavailable or incomplete")
    }
    guard let focusedID = ids[focusedIndex] else { return skip("AX focused window has no CG ID") }
    guard let onScreen = inventory.onScreenOwners() else { return skip("no on-screen CG snapshot") }

    let eligible = eligibleWindows(windows, ids: ids, owners: onScreen, pid: pid)
    let eligibleIDs = eligible.map(\.id)
    guard let cursor = eligible.firstIndex(where: { $0.id == focusedID }) else {
      return skip("focused ID \(focusedID) not in eligible IDs \(eligibleIDs)")
    }
    guard eligible.count > 1 else { return skip("focused ID \(focusedID) is the only eligible window") }

    let target = target(direction, in: pid, eligible: eligible, cursor: cursor)

    // Do not use the old snapshot if focus, either AX association, or current
    // on-screen ownership changed. Never retarget or retry this invocation.
    trace("selected \(target.id) from focused \(focusedID); eligible IDs \(eligibleIDs)")
    if let reason = try inventory.staleReason(focused: focused, id: focusedID, target: target, pid: pid) {
      return skip(reason)
    }
    guard isAppActive() else { return skip("app no longer active before raise") }

    try raise(target.window)
    trace("AX accepted raise of \(target.id)")
    return (focusedID, target.id)
  }

  private static func eligibleWindows<Window>(
    _ windows: [Window], ids: [CGWindowID?], owners onScreen: [CGWindowID: Set<pid_t>], pid: pid_t,
  ) -> [(id: CGWindowID, window: Window)] {
    let idCounts = Dictionary(ids.compactMap(\.self).map { ($0, 1) }, uniquingKeysWith: +)
    return zip(ids, windows)
      .compactMap { id, window -> (id: CGWindowID, window: Window)? in
        guard let id, id != kCGNullWindowID, idCounts[id] == 1, onScreen[id] == [pid] else { return nil }

        return (id, window)
      }
      .sorted { $0.id < $1.id }
  }

  private static func target<Window>(
    _ direction: Direction, in pid: pid_t, eligible: [(id: CGWindowID, window: Window)], cursor: Int,
  ) -> (id: CGWindowID, window: Window) {
    let focusedID = eligible[cursor].id
    switch direction {
    case .next:
      return eligible[(cursor + 1) % eligible.count]
    case let .previous(history):
      let previous = history.flatMap { item in
        item.processIdentifier == pid && item.current == focusedID && item.previous != focusedID ? item.previous : nil
      }
      if let prior = eligible.first(where: { $0.id == previous }) {
        return prior
      } else {
        return eligible[(cursor + eligible.count - 1) % eligible.count]
      }
    }
  }

  private static func onScreenOwners() -> [CGWindowID: Set<pid_t>]? {
    guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] else { return nil }

    return rows.reduce(into: [:]) { owners, row in
      guard let id = row[kCGWindowNumber as String] as? CGWindowID,
            let owner = row[kCGWindowOwnerPID as String] as? pid_t else { return }

      owners[id, default: []].insert(owner)
    }
  }
}
