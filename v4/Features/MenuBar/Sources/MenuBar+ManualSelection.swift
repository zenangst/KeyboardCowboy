import AccessibilitySystem
import AppKit
import ApplicationServices
import Commands

public extension MenuBar {
  enum ManualSelectionError: Error, Equatable {
    case invalidTokenTitle
    case savedApplicationDoesNotMatch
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
    let pid = application.processIdentifier
    guard pid > 0, pid != getpid(), let launchDate = application.launchDate else {
      throw ManualSelectionError.frontmostTargetChanged
    }

    @Sendable func verifyTarget() throws {
      guard AXIsProcessTrusted() else { throw ManualSelectionError.accessibilityRequired }
      guard let frontmost = NSWorkspace.shared.frontmostApplication, !frontmost.isTerminated,
            frontmost.processIdentifier == pid, frontmost.launchDate == launchDate
      else {
        throw ManualSelectionError.frontmostTargetChanged
      }
    }

    try verifyTarget()
    return try await accessibility.withApplication(processIdentifier: pid) { session in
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
}

extension MenuBar {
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
