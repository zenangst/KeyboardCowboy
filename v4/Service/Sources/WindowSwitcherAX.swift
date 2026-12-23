import AccessibilitySystem
import AppKit
import Carbon

@MainActor
final class WindowSwitcherAX {
  final class Entry: Equatable, Sendable {
    let identity: AccessibilitySystem.Session.WindowIdentity
    let title: String

    init(identity: AccessibilitySystem.Session.WindowIdentity, title: String) {
      self.identity = identity
      self.title = title
    }

    static func == (lhs: Entry, rhs: Entry) -> Bool { lhs === rhs }
  }

  typealias Item = WindowSwitcherSession<Entry>.Item
  private let client = AccessibilitySystem.Client()
  private var snapshot: [CGWindowID: Item] = [:]

  func enumerate() async throws -> [Item] {
    guard let rows = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID,
    ) as? [[String: Any]] else { return [] }

    var order: [CGWindowID] = []
    var owners: [CGWindowID: pid_t] = [:]
    for row in rows {
      guard row[kCGWindowLayer as String] as? Int == 0,
            let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
            let id = row[kCGWindowNumber as String] as? CGWindowID else { continue }
      guard owners[id] == nil else { return [] }

      owners[id] = pid
      order.append(id)
    }
    let previous = snapshot
    var result: [CGWindowID: Item] = [:]
    for pid in Set(owners.values) {
      try Task.checkCancellation()
      guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
            !app.isHidden, let launch = app.launchDate, let name = app.localizedName else { continue }

      let ids = Set(order.filter { owners[$0] == pid })
      let items = try? await entries(pid: pid, launch: launch, name: name, ids: ids, previous: previous)
      guard !app.isTerminated else { continue }

      for item in items ?? [] { result[item.target.id] = item }
    }
    snapshot = result
    return order.compactMap { result[$0] }
  }

  private func entries(
    pid: pid_t, launch: Date, name: String, ids: Set<CGWindowID>, previous: [CGWindowID: Item],
  ) async throws -> [Item] {
    try await client.withApplication(processIdentifier: pid) { session -> [Item] in
      try WindowFocusTarget.readCandidates { incomplete in
        var seen = Set<CGWindowID>()
        var items: [Item] = []
        let windows = try session.windows(limit: 128)
        for (window, candidate) in try zip(windows, session.windowIDCandidates(for: windows)) {
          guard let id = candidate, ids.contains(id) else { continue }
          guard seen.insert(id).inserted else { return [] }
          guard try session.processIdentifier(of: window) == pid,
                try session.read(.subrole, of: window) == kAXStandardWindowSubrole else { continue }

          let target = WindowFocusTarget(id: id, pid: pid, launchDate: launch)
          if let old = previous[id] {
            guard old.target == target else { continue }
            guard try session.matchesWindow(old.element.identity, window) else {
              incomplete = true
              continue
            }

            items.append(old)
          } else {
            let title = (try? session.read(.title, of: window)) ?? ""
            let entry = try Entry(
              identity: session.windowIdentity(window),
              title: title.isEmpty ? name : "\(name) — \(title)",
            )
            items.append(Item(target: target, element: entry))
          }
        }
        if ids.contains(where: { previous[$0] != nil && !seen.contains($0) }) { incomplete = true }
        return items
      }
    }
  }

  func activate(_ item: Item, from source: NSRunningApplication, isCurrent: () -> Bool) async throws -> Bool {
    let target = item.target
    guard let app = NSRunningApplication(processIdentifier: target.pid), target.matches(app),
          isCurrent() else { return false }

    let raised = try await client.withApplication(processIdentifier: target.pid) { session in
      try session.raiseWindow(item.element.identity, matching: { window in
        try session.windowIDCandidate(for: window, matching: target.id) != nil &&
          session.processIdentifier(of: window) == target.pid &&
          session.read(.subrole, of: window) == kAXStandardWindowSubrole
      }, isCurrent: {
        target.matches(app) && !app.isHidden && target.exists(onScreenOnly: true) &&
          NSWorkspace.shared.frontmostApplication == source && !IsSecureEventInputEnabled() && AXIsProcessTrusted()
      })
    }
    guard raised, !Task.isCancelled, target.matches(app) else { return false }

    if NSWorkspace.shared.frontmostApplication == app { return true }
    guard isCurrent(), NSWorkspace.shared.frontmostApplication == source,
          app.activate(from: source) else { return false }

    // Activation is asynchronous. Wait for the transfer without requesting it twice.
    for _ in 0 ..< 15 {
      if NSWorkspace.shared.frontmostApplication == app { return target.matches(app) }
      guard NSWorkspace.shared.frontmostApplication == source else { return false }

      try await Task.sleep(for: .milliseconds(20))
    }
    return false
  }

  func focused(_ item: Item) async throws -> Item? {
    let target = item.target
    guard let app = NSWorkspace.shared.frontmostApplication, target.matches(app) else { return nil }

    let verified = try await client.withApplication(processIdentifier: target.pid) { session in
      guard let window = try session.focusedWindow(),
            try session.windowIDCandidate(for: window) == target.id else { return false }

      return try session.matchesWindow(item.element.identity, window)
    }
    return verified && target.matches(app) && NSWorkspace.shared.frontmostApplication == app && target
      .exists(onScreenOnly: true) ? item : nil
  }
}
