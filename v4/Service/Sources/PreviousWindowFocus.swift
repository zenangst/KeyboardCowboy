import AccessibilitySystem
import AppKit
import ApplicationServices
import Spaces

@MainActor
final class PreviousWindowFocus {
  struct Window: Equatable, Sendable {
    let id: CGWindowID
    let pid: pid_t
    let launchDate: Date
  }

  struct History {
    private(set) var current: Window?
    private(set) var previous: Window?

    mutating func record(_ window: Window) {
      guard current != window else { return }

      previous = current
      current = window
    }
  }

  private let accessibility = AccessibilitySystem.Client()
  private let observation = AccessibilitySystem.WindowObservation()
  private var observers: [NSObjectProtocol] = []
  private var observedPID: pid_t?
  private var capture: Task<Void, Never>?
  private var history = History()
  private var switching = false
  private var started = false

  func start() {
    guard !started else { return }
    started = true
    let workspace = NSWorkspace.shared
    observers = [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification].map { name in
      workspace.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.refresh() }
      }
    }
    refresh()
  }

  func stop() {
    started = false
    for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    observers.removeAll()
    observation.stop()
    observedPID = nil
    capture?.cancel()
    capture = nil
  }

  private func refresh() {
    guard started else { return }
    let app = NSWorkspace.shared.frontmostApplication
    if observedPID != app?.processIdentifier {
      observation.stop()
      observedPID = nil
    }
    if observedPID == nil, let app, app.processIdentifier != getpid(), AXIsProcessTrusted() {
      if (try? observation.start(processIdentifier: app.processIdentifier, events: [.focusChanged], receive: { [weak self] _ in
        self?.refresh()
      })) != nil {
        observedPID = app.processIdentifier
      }
    }
    guard !switching else { return }

    capture?.cancel()
    capture = Task { [weak self] in
      guard let self, let app else { return }
      // Activation can arrive before the new key window is readable through AX and CG.
      for _ in 0 ..< 6 {
        guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication == app else { return }
        if let window = try? await focusedWindow(of: app), !Task.isCancelled {
          history.record(window)
          return
        }
        try? await Task.sleep(for: .milliseconds(30))
      }
    }
  }

  func run(using spaces: Spaces.Navigator, acrossSpaces: Bool) async throws -> Bool {
    guard let source = try await focusedWindow(of: NSWorkspace.shared.frontmostApplication) else { return false }
    capture?.cancel()
    history.record(source)
    guard let target = history.previous, let app = NSRunningApplication(processIdentifier: target.pid),
          app.launchDate == target.launchDate, !app.isHidden, !app.isTerminated else { return false }

    switching = true
    defer {
      switching = false
      refresh()
    }
    if !Self.contains(target, onScreenOnly: true) {
      guard acrossSpaces, Self.contains(target, onScreenOnly: false), let start = Spaces.snapshot(),
            let id = Spaces.destination(for: target.id, in: start), id != start.currentID,
            try await spaces.reveal(id, from: start) else { return false }
    }
    guard Self.contains(target, onScreenOnly: true), let frontmost = NSWorkspace.shared.frontmostApplication else { return false }
    let raised = try await accessibility.withApplication(processIdentifier: target.pid) { session in
      let matches = try session.windows().filter { try session.windowIDCandidate(for: $0) == target.id }
      guard matches.count == 1, let window = matches.first,
            try session.read(.subrole, of: window) != NSAccessibility.Subrole.systemDialog.rawValue,
            app.launchDate == target.launchDate, !app.isHidden, !app.isTerminated,
            Self.contains(target, onScreenOnly: true), NSWorkspace.shared.frontmostApplication == frontmost
      else { return false }

      try session.perform(.raise, on: window)
      return true
    }
    guard raised else { return false }

    if NSWorkspace.shared.frontmostApplication != app {
      guard NSWorkspace.shared.frontmostApplication == frontmost, app.activate(from: frontmost) else { return false }
    }
    for _ in 0 ..< 15 {
      if try await focusedWindow(of: app) == target {
        history.record(target)
        return true
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    return false
  }

  private func focusedWindow(of app: NSRunningApplication?) async throws -> Window? {
    guard let app, app.processIdentifier != getpid(), let launchDate = app.launchDate,
          NSWorkspace.shared.frontmostApplication == app else { return nil }

    let pid = app.processIdentifier
    let id = try await accessibility.withApplication(processIdentifier: pid) { session -> CGWindowID? in
      guard let window = try session.focusedWindow(),
            try session.read(.subrole, of: window) != NSAccessibility.Subrole.systemDialog.rawValue else { return nil }

      return try session.windowIDCandidate(for: window)
    }
    guard let id, NSWorkspace.shared.frontmostApplication == app else { return nil }
    let window = Window(id: id, pid: pid, launchDate: launchDate)
    return Self.contains(window, onScreenOnly: true) ? window : nil
  }

  private nonisolated static func contains(_ window: Window, onScreenOnly: Bool) -> Bool {
    let options: CGWindowListOption = [onScreenOnly ? .optionOnScreenOnly : .optionAll, .excludeDesktopElements]
    let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    return rows.contains {
      $0[kCGWindowNumber as String] as? CGWindowID == window.id
        && $0[kCGWindowOwnerPID as String] as? pid_t == window.pid
        && $0[kCGWindowLayer as String] as? Int == 0
    }
  }
}
