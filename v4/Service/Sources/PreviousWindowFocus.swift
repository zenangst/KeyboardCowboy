import AccessibilitySystem
import AppKit
import ApplicationServices
import ScriptingFeature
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
    struct Entry: Equatable {
      let bundleID: String
      let pid: pid_t
      let launchDate: Date?
    }

    private var current: Entry?
    private(set) var previous: Entry?
    private var generation = UUID()
    private var predecessorGeneration: UUID?

    mutating func record(_ entry: Entry) {
      guard current != entry else { return }

      predecessorGeneration = generation
      generation = UUID()
      if current?.bundleID != entry.bundleID { previous = current }
      current = entry
    }

    struct HandoffEffects {
      let history: @MainActor () -> ApplicationHistory
      let frontmost: @MainActor () -> Entry?
      let running: @MainActor (Entry) -> Bool
      let chainGeneration: UUID
      let authorizedChain: @MainActor () throws -> (generation: UUID, script: AppleScript.CompiledFileSnapshot)?
      let launch: @MainActor () async throws -> Entry?
      let execute: @MainActor (AppleScript.CompiledFileSnapshot) async throws -> Bool
      let restore: @MainActor (Entry, Entry) async throws -> Bool
    }

    /// Only observed transitions count. The host must independently verify launch identity and the entire chain grant.
    @MainActor func runCompiledHandoff(
      from source: Entry, to bundleID: String,
      effects: HandoffEffects,
    ) async throws -> Bool {
      guard source == current, source.pid > 0, source.launchDate != nil, !source.bundleID.isEmpty,
            !bundleID.isEmpty, bundleID != source.bundleID, !Task.isCancelled,
            let receipt = try effects.authorizedChain(), receipt.generation == effects.chainGeneration,
            effects.running(source), effects.frontmost() == source,
            effects.history().generation == generation, !Task.isCancelled,
            let target = try await effects.launch(), target.bundleID == bundleID, target.launchDate != nil,
            target.pid > 0, target.pid != source.pid else { return false }

      let opened = effects.history()
      guard opened.current == target, opened.previous == source,
            opened.predecessorGeneration == generation else { return false }

      func stillOwned() throws -> Bool {
        guard !Task.isCancelled, let grant = try effects.authorizedChain(), grant.generation == effects.chainGeneration,
              grant.script.path.utf8.elementsEqual(receipt.script.path.utf8),
              grant.script.bytes == receipt.script.bytes,
              effects.running(source), effects.running(target), effects.frontmost() == target else { return false }

        return effects.history().generation == opened.generation && !Task.isCancelled
      }
      guard try stillOwned(), try await effects.execute(receipt.script), try stillOwned(),
            try await effects.restore(target, source), !Task.isCancelled, effects.running(source),
            effects.frontmost() == source else { return false }

      let returned = effects.history()
      return returned.current == source && returned.predecessorGeneration == opened.generation
    }
  }

  private let accessibility: AccessibilitySystem.Client
  private let frontmostApplication: @MainActor () -> NSRunningApplication?
  private let readFocused: @MainActor (NSRunningApplication?) async throws -> Window?
  private let observation = AccessibilitySystem.WindowObservation()
  private var observers: [NSObjectProtocol] = []
  private var observedPID: pid_t?
  private var capture: Task<Void, Never>?
  private var captureRevision: UInt64 = 0
  private var verifiedRevision: UInt64?
  private var history = History()
  private var applicationHistory = ApplicationHistory()
  private var recentByPID: [pid_t: AppHistory] = [:]
  private var switching = false
  private var started = false
  var observedFocus: ((Window) -> Void)?

  init(
    frontmostApplication: @escaping @MainActor () -> NSRunningApplication? = {
      NSWorkspace.shared.frontmostApplication
    },
    readFocused: (@MainActor (NSRunningApplication?) async throws -> Window?)? = nil,
  ) {
    self.frontmostApplication = frontmostApplication
    let accessibility = AccessibilitySystem.Client()
    self.accessibility = accessibility
    self.readFocused = readFocused ?? { try await Window.focused(in: $0, using: accessibility) }
  }

  func start() {
    guard !started else { return }

    started = true
    let workspace = NSWorkspace.shared
    observers = [
      NSWorkspace.didActivateApplicationNotification,
      NSWorkspace.activeSpaceDidChangeNotification,
    ].map { name in
      workspace.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.refresh() }
      }
    }
    observers.append(workspace.notificationCenter.addObserver(
      forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main,
    ) { [weak self] notification in
      guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      else { return }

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
    invalidateCapture()
    applicationHistory = .init()
    recentByPID.removeAll()
  }

  func previousRunningApplication(relativeTo app: NSRunningApplication) -> NSRunningApplication? {
    recordApplication(app)
    guard let previous = applicationHistory.previous, let launchDate = previous.launchDate,
          let running = NSRunningApplication(processIdentifier: previous.pid),
          running.launchDate == launchDate, running.bundleIdentifier == previous.bundleID, !running.isTerminated
    else { return nil }

    return running
  }

  func activateLastApplication(
    from source: NSRunningApplication?,
    expected: NSRunningApplication? = nil,
  ) async throws -> Bool {
    guard let source, source.processIdentifier != getpid(),
          source.bundleIdentifier != Bundle.main.bundleIdentifier else { return false }

    return try await Self.activateLastApplication(
      from: source,
      frontmost: { NSWorkspace.shared.frontmostApplication },
      identity: { app in
        guard !app.isTerminated,
              let bundleID = app.bundleIdentifier,
              let launchDate = app.launchDate else { return nil }

        return .init(bundleID: bundleID, pid: app.processIdentifier, launchDate: launchDate)
      },
      previous: { source in
        let target = self.previousRunningApplication(relativeTo: source)
        if let expected, !KeyboardActivation.Peek.sameApplication(expected, target) { return nil }
        return target
      },
      activate: { target, source in target.activate(from: source, options: []) },
    )
  }

  static func activateLastApplication<App>(
    from source: App,
    frontmost: () -> App?,
    identity: (App) -> ApplicationHistory.Entry?,
    previous: (App) -> App?,
    activate: (App, App) -> Bool,
    wait: () async throws -> Void = { try await Task.sleep(for: .milliseconds(30)) },
  ) async throws -> Bool {
    try Task.checkCancellation()
    guard let sourceID = identity(source), frontmost().flatMap(identity) == sourceID,
          let target = previous(source), let current = frontmost(), identity(current) == sourceID,
          identity(source) == sourceID, let targetID = identity(target), targetID != sourceID
    else { return false }

    try Task.checkCancellation()
    guard activate(target, current) else { return false }

    for attempt in 0 ... 6 {
      try Task.checkCancellation()
      guard identity(target) == targetID, let currentID = frontmost().flatMap(identity) else { return false }

      if currentID == targetID { return true }
      guard currentID == sourceID, attempt < 6 else { return false }

      try await wait()
    }
    return false
  }

  func lastWindow(in app: NSRunningApplication) -> Window? {
    guard let target = recentWindows(in: app).first, target.exists(onScreenOnly: false) else { return nil }

    return target
  }

  func recentWindows(in app: NSRunningApplication) -> [Window] {
    recentByPID[app.processIdentifier]?.windows.filter { $0.matches(app) } ?? []
  }

  private func record(_ window: Window) {
    observedFocus?(window)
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

    let app = frontmostApplication()
    recordApplication(app)
    if observedPID != app?.processIdentifier {
      observation.stop()
      observedPID = nil
    }
    if observedPID == nil, let app, app.processIdentifier != getpid(), AXIsProcessTrusted(), (try? observation.start(
      processIdentifier: app.processIdentifier,
      events: [.focusChanged],
      receive: { [weak self] _ in
        self?.refresh()
      },
    )) != nil {
      observedPID = app.processIdentifier
    }
    guard !switching else { return }

    captureFocus(of: app)
  }
}

extension PreviousWindowFocus {
  @discardableResult
  func captureFocus(of app: NSRunningApplication?) -> Task<Void, Never>? {
    invalidateCapture()
    guard let app else { return nil }

    let revision = captureRevision
    capture = Task { [weak self] in
      guard let self else { return }

      // Activation can arrive before the new key window is readable through AX and CG.
      for _ in 0 ..< 6 {
        guard !Task.isCancelled, frontmostApplication() == app else { return }

        if let window = try? await readFocused(app), !Task.isCancelled, captureRevision == revision,
           frontmostApplication() == app, window.matches(app) {
          verifiedRevision = revision
          record(window)
          return
        }
        try? await Task.sleep(for: .milliseconds(30))
      }
    }
    return capture
  }

  private func invalidateCapture() {
    captureRevision &+= 1
    capture?.cancel()
    capture = nil
  }

  func captureOutgoingWindow(from source: ServiceRunner.RunState.Target, validate: () throws -> Void) async throws {
    try Task.checkCancellation()
    guard !switching, source.matches(frontmostApplication())
    else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

    for _ in 0 ..< 2 {
      let revision = captureRevision
      let window = try await readOutgoingWindow(of: source.application)
      try Task.checkCancellation()
      try validate()
      guard !switching, source.matches(frontmostApplication())
      else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

      if revision == captureRevision {
        finishOutgoingCapture(window?.matches(source.application) == true ? window : nil)
        return
      }
      if verifiedRevision == captureRevision, history.current?.matches(source.application) == true { return }
      // A pending observer superseded the sample without verifying a replacement. Take one fresh read.
    }
    finishOutgoingCapture(nil)
  }

  private func readOutgoingWindow(of app: NSRunningApplication) async throws -> Window? {
    do {
      return try await readFocused(app)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return nil
    }
  }

  private func finishOutgoingCapture(_ window: Window?) {
    invalidateCapture()
    if let window {
      record(window)
    } else {
      // An unverified departure is a break in the timeline, not an older window to toggle to.
      history = .init()
    }
  }

  func run(using spaces: Spaces.Navigator, acrossSpaces: Bool) async throws -> Bool {
    try await switchToPrevious { target in
      guard let app = NSRunningApplication(processIdentifier: target.pid),
            target.matches(app), !app.isHidden else { return false }

      if !target.exists(onScreenOnly: true) {
        guard acrossSpaces, target.exists(onScreenOnly: false), let start = Spaces.snapshot(),
              let id = Spaces.destination(for: target.id, in: start), id != start.currentID,
              try await spaces.reveal(id, from: start) else { return false }
      }
      return try await target.focus(using: accessibility)
    }
  }

  func switchToPrevious(focus: (Window) async throws -> Bool) async throws -> Bool {
    let app = frontmostApplication()
    let revision = captureRevision
    guard let app, let source = try await readFocused(app), frontmostApplication() == app, source.matches(app),
          revision == captureRevision || (verifiedRevision == captureRevision && history.current == source)
    else { return false }

    try Task.checkCancellation()
    invalidateCapture()
    record(source)
    guard let target = history.previous else { return false }

    switching = true
    defer {
      switching = false
      refresh()
    }
    guard try await focus(target) else { return false }

    try Task.checkCancellation()
    record(target)
    return true
  }
}
