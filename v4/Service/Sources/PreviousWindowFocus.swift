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

        if let window = try? await Window.focused(in: app, using: accessibility), !Task.isCancelled {
          history.record(window)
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
    history.record(source)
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

    history.record(target)
    return true
  }
}
