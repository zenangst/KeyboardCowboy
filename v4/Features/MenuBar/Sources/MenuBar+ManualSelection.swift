import AccessibilitySystem
import AppKit
import ApplicationServices
import Commands

public extension MenuBar {
  enum ManualSelectionError: Error, Equatable {
    case invalidTokenTitle
    case savedApplicationDoesNotMatch
    case namedApplicationNotUniquelyRunning
    case frontmostTargetChanged
    case focusedWindowChanged
    case accessibilityRequired
    case notSelectableMenuItem
  }

  /// Presses one enabled leaf item in the supplied frontmost app. Returns false
  /// for a missing enabled path. A press failure may have taken effect; never retry it.
  @MainActor
  static func executeManual(
    _ command: Command.MenuBar, in application: NSRunningApplication,
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .init(),
  ) async throws -> Bool {
    try await executeInFrontmost(
      command, application: application, using: accessibility, budget: budget,
    )
  }

  /// Presses one enabled leaf without activating or changing focus. Supply the app
  /// and verified focused window captured at the trigger, before scheduling work.
  @MainActor
  static func executePinned(
    _ command: Command.MenuBar, in application: NSRunningApplication, focusedWindowID: CGWindowID,
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .init(),
  ) async throws -> Bool {
    try await executeInFrontmost(
      command, application: application, focusedWindowID: focusedWindowID, using: accessibility, budget: budget,
    )
  }

  /// Activates one already-running instance of the saved app, then presses one enabled leaf.
  @MainActor
  static func executeManualInNamedApplication(
    _ command: Command.MenuBar,
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .init(),
  ) async throws -> Bool {
    let clock = ContinuousClock()
    return try await executeManualInNamedApplication(
      command, workspace: .init(running: ManualTarget.running, frontmost: ManualTarget.frontmost,
                                activate: { target in
                                  guard AXIsProcessTrusted() else { throw ManualSelectionError.accessibilityRequired }

                                  return target.activate()
                                }),
      now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
      select: { target, verifyFocus in
        try await executeSelection(
          command,
          target: target,
          using: accessibility,
          budget: budget,
          verifyFocus: verifyFocus,
        )
      },
    )
  }
}

extension MenuBar {
  @MainActor
  private static func executeInFrontmost(
    _ command: Command.MenuBar, application: NSRunningApplication, focusedWindowID: CGWindowID? = nil,
    using accessibility: AccessibilitySystem.Client, budget: AccessibilitySystem.TraversalBudget,
  ) async throws -> Bool {
    try Task.checkCancellation()
    try validateManualCommand(command, bundleIdentifier: application.bundleIdentifier)
    let target = ManualTarget(application)
    guard target.isVerifiable else { throw ManualSelectionError.frontmostTargetChanged }
    guard focusedWindowID != kCGNullWindowID else { throw ManualSelectionError.focusedWindowChanged }

    return try await executeSelection(
      command, target: target, focusedWindowID: focusedWindowID, using: accessibility, budget: budget,
    ) {
      try target.verify(frontmost: ManualTarget.frontmost())
    }
  }

  struct ManualWorkspace {
    let running: (String) -> [ManualTarget]
    let frontmost: @Sendable () -> ManualTarget?
    let activate: (ManualTarget) throws -> Bool
  }

  @MainActor
  static func executeManualInNamedApplication(
    _ command: Command.MenuBar, workspace: ManualWorkspace,
    now: () -> ContinuousClock.Instant,
    sleep: @MainActor (ContinuousClock.Instant) async throws -> Void,
    select: @MainActor (ManualTarget, @escaping @Sendable () throws -> Void) async throws -> Bool,
  ) async throws -> Bool {
    try Task.checkCancellation()
    let identifier = command.application?.bundleIdentifier
    try validateManualCommand(command, bundleIdentifier: identifier)
    guard let identifier, Command.Open.isBundleIdentifier(identifier) else {
      throw ManualSelectionError.savedApplicationDoesNotMatch
    }

    // shortcut: v3 did not resolve the process after opening a saved path; require one running instance until
    // launch can identify it.
    let frontmost = workspace.frontmost
    let matches = workspace.running(identifier)
    guard matches.count == 1, let target = matches.first, target.isVerifiable else {
      throw ManualSelectionError.namedApplicationNotUniquelyRunning
    }

    if frontmost() != target {
      try Task.checkCancellation()
      guard try workspace.activate(target)
      else { throw TargetError.activationFailed(processIdentifier: target.processIdentifier) }

      let deadline = now() + .seconds(1)
      while true {
        try Task.checkCancellation()
        let instant = now()
        guard instant < deadline
        else { throw TargetError.activationFailed(processIdentifier: target.processIdentifier) }

        if frontmost() == target { break }

        try await sleep(min(instant + .milliseconds(50), deadline))
      }
    }

    try Task.checkCancellation()
    return try await select(target) { try target.verify(frontmost: frontmost()) }
  }

  @MainActor
  private static func executeSelection(
    _ command: Command.MenuBar, target: ManualTarget, focusedWindowID: CGWindowID? = nil,
    using accessibility: AccessibilitySystem.Client,
    budget: AccessibilitySystem.TraversalBudget,
    verifyFocus: @escaping @Sendable () throws -> Void,
  ) async throws -> Bool {
    @Sendable func verifyTarget() throws {
      guard AXIsProcessTrusted() else { throw ManualSelectionError.accessibilityRequired }

      try verifyFocus()
    }

    try verifyTarget()
    return try await accessibility.withApplication(processIdentifier: target.processIdentifier) { session in
      func verifyInSession() throws {
        try verifySelectionTarget(verifyApplication: verifyTarget, expectedWindowID: focusedWindowID) {
          guard let window = try session.focusedWindow(), let id = try session.windowIDCandidate(for: window),
                let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
                rows.contains(where: {
                  $0[kCGWindowNumber as String] as? CGWindowID == id
                    && $0[kCGWindowOwnerPID as String] as? pid_t == target.processIdentifier
                })
          else { return nil }

          return id
        }
      }

      try verifyInSession()
      return try execute(command.tokens, in: session, budget: budget, verifyMiss: verifyInSession) { item in
        try pressManualItem(
          isMenuItem: session.read(.role, of: item).rawValue == kAXMenuItemRole,
          isLeaf: (optional { try session.children(of: item) } ?? []).isEmpty,
          isEnabled: session.read(.enabled, of: item),
          verifyTarget: verifyInSession,
          perform: { try session.perform($0, on: item) },
        )
      }
    }
  }

  static func verifySelectionTarget(
    verifyApplication: () throws -> Void, expectedWindowID: CGWindowID?, focusedWindowID: () throws -> CGWindowID?,
  ) throws {
    try verifyApplication()
    if let expectedWindowID {
      guard try focusedWindowID() == expectedWindowID else { throw ManualSelectionError.focusedWindowChanged }

      // The focused-window read performs IPC; check that the app is still frontmost after it returns.
      try verifyApplication()
    }
  }

  static func validateManualCommand(_ command: Command.MenuBar, bundleIdentifier: String?) throws {
    guard !command.tokens.isEmpty else { throw ExecutionError.emptyTokens }
    guard command.tokens.allSatisfy({ token in
      switch token {
      case let .menuItem(name): name.contains { !$0.isWhitespace }
      case let .menuItems(name, fallback):
        name.contains { !$0.isWhitespace } && fallback.contains { !$0.isWhitespace }
      }
    }) else { throw ManualSelectionError.invalidTokenTitle }

    if let application = command.application, application.bundleIdentifier != bundleIdentifier {
      throw ManualSelectionError.savedApplicationDoesNotMatch
    }
  }

  static func pressManualItem(
    isMenuItem: @autoclosure () throws -> Bool,
    isLeaf: @autoclosure () throws -> Bool,
    isEnabled: @autoclosure () throws -> Bool,
    verifyTarget: () throws -> Void,
    perform: (AccessibilitySystem.Action) throws -> Void,
  ) throws {
    guard try isMenuItem(), try isLeaf(), try isEnabled() else {
      throw ManualSelectionError.notSelectableMenuItem
    }

    try verifyTarget()
    try perform(.press)
  }
}
