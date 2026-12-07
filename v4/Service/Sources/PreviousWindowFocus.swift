import AccessibilitySystem
import AppKit
import ApplicationServices
import Spaces

@MainActor
final class PreviousWindowFocus {
  typealias Window = WindowFocusTarget

  struct History {
    private(set) var current: Window?
    private(set) var previous: Window?

    mutating func record(_ window: Window) {
      guard current != window else { return }

      previous = current
      current = window
    }
  }

  struct AppHistory {
    private(set) var windows: [Window] = []

    mutating func record(_ window: Window) {
      if windows.first?.launchDate != window.launchDate { windows.removeAll() }
      guard windows.first != window else { return }

      windows.removeAll { $0.id == window.id }
      windows.insert(window, at: 0)
      if windows.count > 8 { windows.removeLast() }
    }
  }

  struct ApplicationHistory {
    struct Entry {
      let bundleID: String
      let pid: pid_t
      let launchDate: Date?
    }

    private var current: Entry?
    private(set) var previous: Entry?

    mutating func record(_ entry: Entry) {
      if current?.bundleID != entry.bundleID { previous = current }
      current = entry
    }
  }

  private let accessibility = AccessibilitySystem.Client()
  private let observation = AccessibilitySystem.WindowObservation()
  private var observers: [NSObjectProtocol] = []
  private var observedPID: pid_t?
  private var capture: Task<Void, Never>?
  private var history = History()
  private var applicationHistory = ApplicationHistory()
  private var recentByPID: [pid_t: AppHistory] = [:]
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
    observers.append(workspace.notificationCenter.addObserver(
      forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main,
    ) { [weak self] notification in
      guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }

      let pid = app.processIdentifier
      let launchDate = app.launchDate
      MainActor.assumeIsolated {
        guard let self, self.recentByPID[pid]?.windows.first?.launchDate == launchDate else { return }

        self.recentByPID.removeValue(forKey: pid)
      }
    })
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
    applicationHistory = .init()
    recentByPID.removeAll()
  }

  func previousAppBundleIdentifier(relativeTo app: NSRunningApplication?) -> String? {
    recordApplication(app)
    return applicationHistory.previous?.bundleID
  }

  func previousRunningApplication(relativeTo app: NSRunningApplication) -> NSRunningApplication? {
    recordApplication(app)
    guard let previous = applicationHistory.previous, let launchDate = previous.launchDate,
          let running = NSRunningApplication(processIdentifier: previous.pid),
          running.launchDate == launchDate, running.bundleIdentifier == previous.bundleID, !running.isTerminated
    else { return nil }

    return running
  }

  func lastWindow(in app: NSRunningApplication) -> Window? {
    guard let target = recentWindows(in: app).first, target.exists(onScreenOnly: false) else { return nil }

    return target
  }

  func recentWindows(in app: NSRunningApplication) -> [Window] {
    guard let windows = recentByPID[app.processIdentifier]?.windows,
          windows.first?.launchDate == app.launchDate else { return [] }

    return windows
  }

  private func record(_ window: Window) {
    history.record(window)
    recentByPID[window.pid, default: AppHistory()].record(window)
  }

  private func recordApplication(_ app: NSRunningApplication?) {
    guard let app, !app.isTerminated, app.processIdentifier != getpid(),
          let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return }

    applicationHistory.record(.init(bundleID: id, pid: app.processIdentifier, launchDate: app.launchDate))
  }

  private func refresh() {
    guard started else { return }

    let app = NSWorkspace.shared.frontmostApplication
    recordApplication(app)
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

        if let window = try? await Window.focused(in: app, using: accessibility), !Task.isCancelled {
          record(window)
          return
        }
        try? await Task.sleep(for: .milliseconds(30))
      }
    }
  }

  func run(using spaces: Spaces.Navigator, acrossSpaces: Bool) async throws -> Bool {
    guard let source = try await Window.focused(in: NSWorkspace.shared.frontmostApplication, using: accessibility)
    else { return false }

    capture?.cancel()
    record(source)
    guard let target = history.previous, let app = NSRunningApplication(processIdentifier: target.pid),
          app.launchDate == target.launchDate, !app.isHidden, !app.isTerminated else { return false }

    switching = true
    defer {
      switching = false
      refresh()
    }
    if !target.exists(onScreenOnly: true) {
      guard acrossSpaces, target.exists(onScreenOnly: false), let start = Spaces.snapshot(),
            let id = Spaces.destination(for: target.id, in: start), id != start.currentID,
            try await spaces.reveal(id, from: start) else { return false }
    }
    guard try await target.focus(using: accessibility) else { return false }

    record(target)
    return true
  }
}
