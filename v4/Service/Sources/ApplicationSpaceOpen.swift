import AccessibilitySystem
import AppKit
import Commands
import os
import OSLog
import Spaces

@MainActor
enum ApplicationSpaceOpen {
  enum Failure: Error { case windowNotFocused }
  enum FocusOutcome: Equatable {
    case notAttempted
    case confirmed
    case unconfirmed
  }

  typealias SubmissionCheck = @Sendable () throws -> Void

  struct PinnedApplication: Sendable {
    let application: NSRunningApplication
    let bundleIdentifier: String
    let processIdentifier: pid_t
    let launchDate: Date?
    let bundleURL: URL?

    init?(_ application: NSRunningApplication) {
      guard let bundleIdentifier = application.bundleIdentifier,
            application.processIdentifier > 0, !application.isTerminated else { return nil }

      self.application = application
      self.bundleIdentifier = bundleIdentifier
      processIdentifier = application.processIdentifier
      // macOS can omit the launch date; matches still requires the same live NSRunningApplication.
      launchDate = application.launchDate
      bundleURL = application.bundleURL
    }

    func matches(_ candidate: NSRunningApplication) -> Bool {
      !application.isTerminated && !candidate.isTerminated &&
        candidate == application && candidate.bundleIdentifier == bundleIdentifier &&
        candidate.processIdentifier == processIdentifier && candidate.launchDate == launchDate && candidate
        .bundleURL == bundleURL
    }

    func isCurrent(in running: [NSRunningApplication]) -> Bool {
      let live = running.filter { !$0.isTerminated && $0.bundleIdentifier == bundleIdentifier }
      return live.count == 1 && matches(live[0])
    }

    func isCurrent() -> Bool {
      isCurrent(in: NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier))
    }
  }

  struct LandedFocus: Sendable {
    private struct State {
      var submittedRaise = false
      var reachedTarget = false
      var interrupted = false
    }

    let frontmost: NSRunningApplication
    let target: NSRunningApplication
    let isCurrent: @Sendable () -> Bool
    private let state = OSAllocatedUnfairLock(initialState: State())

    func observedActivation(_ app: NSRunningApplication?) {
      state.withLock {
        if $0.submittedRaise, app == target {
          $0.reachedTarget = true
        } else if app != frontmost || $0.reachedTarget {
          $0.interrupted = true
        }
      }
    }

    func allowsFocus(
      from frontmostApplication: @autoclosure () -> NSRunningApplication?, submittingRaise: Bool = false,
    ) -> Bool {
      guard !Task.isCancelled, !frontmost.isTerminated, isCurrent() else { return false }

      let current = frontmostApplication()
      return state.withLock {
        guard !$0.interrupted else { return false }

        if !submittingRaise, $0.submittedRaise, current == target { $0.reachedTarget = true }
        guard current == ($0.reachedTarget ? target : frontmost) else { return false }

        if submittingRaise { $0.submittedRaise = true }
        return true
      }
    }
  }

  private struct PhysicalDowns: Equatable, Sendable {
    private let counts = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].map { (type: CGEventType) in
      CGEventSource.counterForEventType(.hidSystemState, eventType: type)
    }

    func isCurrent() -> Bool { self == PhysicalDowns() }
  }

  private struct WindowSelection {
    let target: WindowFocusTarget?
    var local: WindowFocusTarget.LocalWindow?
    var space: Spaces.Snapshot?

    @MainActor func spaceIsCurrent() -> Bool {
      guard let space else { return true }
      guard let current = Spaces.snapshot() else { return false }

      return current.displayID == space.displayID && current.currentID == space.currentID &&
        current.orderedIDs == space.orderedIDs
    }
  }

  private static let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "ApplicationSpaceOpen")

  /// A fallback is safe only when focus was not submitted at all.
  static func perform(
    focus: () async throws -> FocusOutcome,
    fallbackAuthorized: Bool,
    fallback: () async throws -> Bool,
  ) async throws -> Bool {
    try Task.checkCancellation()
    switch try await focus() {
    case .confirmed: return true
    case .unconfirmed: throw Failure.windowNotFocused
    case .notAttempted:
      try Task.checkCancellation()
      guard fallbackAuthorized else { return false }

      return try await fallback()
    }
  }

  /// Never activate an app before the fast jump; once focus is attempted, failure is final.
  static func focusExistingWindowOutcome(
    bundleID: String, from source: NSRunningApplication?, using spaces: Spaces.Navigator,
    history: PreviousWindowFocus, accessibility: AccessibilitySystem.Client,
    standaloneOpen: Bool = false,
    beforeSubmitting: SubmissionCheck? = nil,
    onFocusFailure: ((NSRunningApplication) -> Void)? = nil,
    validate: @escaping (NSRunningApplication) -> Bool = { _ in true },
  ) async throws -> FocusOutcome {
    guard Spaces.canPostSwipe else { return .notAttempted }

    // A drag can switch Spaces using synthetic key downs; it never gets the relaxed focus policy.
    let input = standaloneOpen && source != nil &&
      !CGEventSource.buttonState(.combinedSessionState, button: .left) ? PhysicalDowns() : nil
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    guard apps.count <= 1 else { return .unconfirmed }
    guard let app = apps.first, !app.isHidden else { return .notAttempted }
    guard let pinned = PinnedApplication(app), validate(app) else { return .unconfirmed }

    let selection = try await selectWindow(
      in: app, history: history, accessibility: accessibility, preferCurrentSpace: standaloneOpen,
    )
    try Task.checkCancellation()
    guard pinned.isCurrent(), NSWorkspace.shared.frontmostApplication == source, !app.isHidden,
          validate(app), selection.spaceIsCurrent() else { return .unconfirmed }

    if let local = selection.local {
      return try await focus(
        local.target, in: pinned, using: accessibility, validate: validate, beforeSubmitting: beforeSubmitting,
        landing: watchFocus(from: source, in: pinned, input: input), local: local, validateLanding: {
          selection.spaceIsCurrent() && pinned.isCurrent() && validate(app)
        }, onFocusFailure: onFocusFailure,
      )
    }
    if selection.target?.exists(onScreenOnly: true) != true {
      guard let start = selection.space ?? Spaces.snapshot(),
            let destination = destination(for: selection.target, app: pinned, on: start),
            destination != start.currentID else { return .notAttempted }
      guard pinned.isCurrent(), validate(app), input.map({ $0 == PhysicalDowns() }) ?? true,
            try await spaces.reveal(
              destination, from: start, allowDrag: input == nil, beforeSubmitting: beforeSubmitting,
            ),
            pinned.isCurrent(), validate(app) else { return .unconfirmed }

      return try await focusAfterReveal(
        from: source, target: app, frontmost: { NSWorkspace.shared.frontmostApplication },
        restoreIsCurrent: selection.target == nil ? nil : input?.isCurrent,
        focus: { frontmost in
          let landing = watchFocus(from: frontmost, in: pinned, input: input)
          log.info("Reached application window's Space before activation.")
          return try await focus(
            selection.target, in: pinned, using: accessibility, validate: validate, beforeSubmitting: beforeSubmitting,
            landing: landing, validateLanding: {
              guard let target = selection.target, let current = Spaces.snapshot(displayID: start.displayID)
              else { return false }

              return current.currentID == destination && current.orderedIDs == start.orderedIDs
                && Spaces.destination(for: target.id, in: current) == destination && validate(app)
            }, onFocusFailure: onFocusFailure,
          )
        },
      )
    }

    return try await focus(selection.target, in: pinned, using: accessibility,
                           validate: validate, beforeSubmitting: beforeSubmitting, onFocusFailure: onFocusFailure)
  }

  private static func selectWindow(
    in app: NSRunningApplication, history: PreviousWindowFocus, accessibility: AccessibilitySystem.Client,
    preferCurrentSpace: Bool,
  ) async throws -> WindowSelection {
    let space = preferCurrentSpace ? Spaces.snapshot() : nil
    if let space, let local = try await WindowFocusTarget.preferredLocal(
      in: app, on: space, recent: history.recentWindows(in: app), using: accessibility,
    ) {
      return .init(target: local.target, local: local, space: space)
    }

    var target = history.lastWindow(in: app)
    if target == nil { target = try? await WindowFocusTarget.preferred(in: app, using: accessibility) }
    if let space, let target, Spaces.windowSpaceIDs(target.id)?.contains(space.currentID) == true {
      // The local eligibility check already rejected this window; leave ordinary Open fallback intact.
      return .init(target: nil, space: space)
    }

    return .init(target: target, space: space)
  }

  private static func watchFocus(
    from frontmost: NSRunningApplication?, in pinned: PinnedApplication, input: PhysicalDowns?,
  ) -> LandedFocus? {
    guard let frontmost, let input else { return nil }

    return LandedFocus(frontmost: frontmost, target: pinned.application, isCurrent: {
      input == PhysicalDowns() && pinned.isCurrent()
    })
  }

  static func focusAfterReveal(
    from source: NSRunningApplication?, target: NSRunningApplication, frontmost: () -> NSRunningApplication?,
    restoreIsCurrent: (() -> Bool)?, focus: (NSRunningApplication?) async throws -> FocusOutcome,
  ) async throws -> FocusOutcome {
    try Task.checkCancellation()
    let current = frontmost()
    guard restoreIsCurrent?() ?? true,
          current == source || current == target || (restoreIsCurrent != nil && source != nil && current != nil)
    else { return .unconfirmed }

    return try await focus(current)
  }
}

extension ApplicationSpaceOpen {
  private static func focus(
    _ target: WindowFocusTarget?, in pinned: PinnedApplication, using accessibility: AccessibilitySystem.Client,
    validate: (NSRunningApplication) -> Bool, beforeSubmitting: SubmissionCheck?,
    landing: LandedFocus? = nil, local: WindowFocusTarget.LocalWindow? = nil,
    validateLanding: @escaping () -> Bool = { true }, onFocusFailure: ((NSRunningApplication) -> Void)? = nil,
  ) async throws -> FocusOutcome {
    // With no trusted AX window ID, let the app choose its window after landing.
    guard let target else { return .notAttempted }

    let observation = landing.map { landing in
      NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil,
      ) { notification in
        landing.observedActivation(notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
      }
    }
    defer {
      if let observation { NSWorkspace.shared.notificationCenter.removeObserver(observation) }
    }
    return try await finishFocus(beforeSubmitting: beforeSubmitting, submit: { check in
      try await target.focus(
        using: accessibility, landing: landing, local: local, beforeFocus: check, validateLanding: validateLanding,
      )
    }, isCurrent: {
      pinned.isCurrent() && validate(pinned.application)
    }, onUnconfirmed: onFocusFailure.map { report in
      {
        guard !pinned.application.isHidden, target.exists(onScreenOnly: true), validateLanding(),
              landing?.allowsFocus(from: NSWorkspace.shared.frontmostApplication) ?? true else { return }

        report(pinned.application)
      }
    })
  }

  static func finishFocus(
    beforeSubmitting: SubmissionCheck?, submit: (SubmissionCheck?) async throws -> Bool, isCurrent: () -> Bool,
    onUnconfirmed: (() -> Void)? = nil,
  ) async throws -> FocusOutcome {
    // A failed lookup or Space reveal doesn't imply a window focus request was submitted.
    let submitted = onUnconfirmed.map { _ in OSAllocatedUnfairLock(initialState: false) }
    let check: SubmissionCheck? = if let submitted {
      {
        try beforeSubmitting?()
        submitted.withLock { $0 = true }
      }
    } else {
      beforeSubmitting
    }

    if try await submit(check) { return isCurrent() ? .confirmed : .unconfirmed }
    if !Task.isCancelled, submitted?.withLock({ $0 }) == true, isCurrent() { onUnconfirmed?() }
    return .unconfirmed
  }

  private static func destination(
    for target: WindowFocusTarget?, app: PinnedApplication, on start: Spaces.Snapshot,
  ) -> UInt64? {
    if let target { return Spaces.destination(for: target.id, in: start) }

    return singleWindowSpace(of: app.processIdentifier, on: start)
  }

  private static func singleWindowSpace(of pid: pid_t, on start: Spaces.Snapshot) -> UInt64? {
    let inventory = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    let memberships = inventory.compactMap { row -> [UInt64]? in
      guard row[kCGWindowOwnerPID as String] as? pid_t == pid, row[kCGWindowLayer as String] as? Int == 0,
            let id = row[kCGWindowNumber as String] as? CGWindowID,
            let alpha = row[kCGWindowAlpha as String] as? Double, alpha > 0,
            let bounds = row[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
            frame.width > 100, frame.height > 100 else { return nil }

      return Spaces.windowSpaceIDs(id)
    }
    return uniqueDestination(memberships, on: start.orderedIDs)
  }

  nonisolated static func uniqueDestination(_ memberships: [[UInt64]], on display: [UInt64]) -> UInt64? {
    let spaces = Set(memberships.joined())
    guard spaces.count == 1, let destination = spaces.first, display.contains(destination) else { return nil }

    return destination
  }
}

extension ServiceRunner.Dispatcher {
  func focusFailureReporter(_ command: Command.Application, _ input: Input) -> (NSRunningApplication) -> Void {
    let source = input.frontmost.map(ServiceRunner.RunState.Target.init)
    return { target in
      guard command.action == .open, hasAccessibility(), canPost(), !secureInput(),
            let current = frontmostApplication(), current == target || source?.matches(current) == true else { return }

      report(.activation(command), input)
    }
  }
}
