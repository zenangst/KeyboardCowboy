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
    try Task.checkCancellation()
    try validateManualCommand(command, bundleIdentifier: application.bundleIdentifier)
    let target = ManualTarget(application)
    guard target.isVerifiable else {
      throw ManualSelectionError.frontmostTargetChanged
    }

    return try await executeManual(command, target: target, using: accessibility, budget: budget) {
      try target.verify(frontmost: ManualTarget.frontmost())
    }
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
      command, running: ManualTarget.running, frontmost: ManualTarget.frontmost,
      activate: { target in
        guard AXIsProcessTrusted() else { throw ManualSelectionError.accessibilityRequired }

        return target.activate()
      },
      now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
      select: { target, verifyFocus in
        try await executeManual(command, target: target, using: accessibility, budget: budget, verifyFocus: verifyFocus)
      },
    )
  }
}

extension MenuBar {
  @MainActor
  static func executeManualInNamedApplication(
    _ command: Command.MenuBar,
    running: (String) -> [ManualTarget],
    frontmost: @escaping @Sendable () -> ManualTarget?,
    activate: (ManualTarget) throws -> Bool,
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

    // shortcut: v3 did not resolve the process after opening a saved path; require one running instance until launch can identify it.
    let matches = running(identifier)
    guard matches.count == 1, let target = matches.first, target.isVerifiable else {
      throw ManualSelectionError.namedApplicationNotUniquelyRunning
    }

    if frontmost() != target {
      try Task.checkCancellation()
      guard try activate(target) else { throw TargetError.activationFailed(processIdentifier: target.processIdentifier) }

      let deadline = now() + .seconds(1)
      while true {
        try Task.checkCancellation()
        let instant = now()
        guard instant < deadline else { throw TargetError.activationFailed(processIdentifier: target.processIdentifier) }

        if frontmost() == target { break }

        try await sleep(min(instant + .milliseconds(50), deadline))
      }
    }

    try Task.checkCancellation()
    return try await select(target) { try target.verify(frontmost: frontmost()) }
  }

  @MainActor
  private static func executeManual(
    _ command: Command.MenuBar, target: ManualTarget,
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
      try verifyTarget()
      let selected = try execute(command.tokens, in: session, budget: budget) { item in
        try pressManualItem(
          isMenuItem: session.read(.role, of: item).rawValue == kAXMenuItemRole,
          isLeaf: (optional { try session.children(of: item) } ?? []).isEmpty,
          isEnabled: session.read(.enabled, of: item),
          verifyTarget: verifyTarget,
          perform: { try session.perform($0, on: item) },
        )
      }
      if !selected { try verifyTarget() }
      return selected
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
