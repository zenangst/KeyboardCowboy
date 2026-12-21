import AccessibilitySystem
import AppKit
import CoreGraphics
import Darwin

public extension WindowTiling {
  /// Picks an enabled native tiling item in the supplied application's menu.
  /// The caller owns activation and window selection. Returns false for an
  /// unavailable menu/action; true means AX accepted the pick, not that the
  /// native layout settled. No geometry fallback or fill history is applied.
  @discardableResult
  static func execute(
    _ action: Action, in processIdentifier: pid_t, using accessibility: AccessibilitySystem.Client = .init(),
  ) async throws -> Bool {
    guard processIdentifier > 0, processIdentifier != getpid() else { return false }

    return try await accessibility.withApplication(processIdentifier: processIdentifier) { session in
      try execute(action, in: session)
    }
  }

  /// Picks a native action only while the supplied window is focused and on screen.
  @discardableResult
  static func execute(
    _ action: Action, onFocusedWindow id: CGWindowID, of application: NSRunningApplication,
    using accessibility: AccessibilitySystem.Client = .init(),
  ) async throws -> Bool {
    let pid = application.processIdentifier
    guard pid > 0, pid != getpid(), id != kCGNullWindowID,
          NSWorkspace.shared.frontmostApplication?.isEqual(application) == true else { return false }

    return try await accessibility.withApplication(processIdentifier: pid) { session in
      func matchesFocus() throws -> Bool {
        guard let window = try session.focusedWindow(), try session.windowIDCandidate(for: window) == id,
              onScreenFrame(id: id, pid: pid) != nil
        else { return false }

        return NSWorkspace.shared.frontmostApplication?.isEqual(application) == true
      }
      guard try matchesFocus() else { return false }

      return try execute(action, in: session, canPick: matchesFocus)
    }
  }

  internal static func execute(
    _ action: Action, in session: AccessibilitySystem.Session, canPick: () throws -> Bool = { true },
  ) throws -> Bool {
    guard let root = try session.menuBar() else { return false }

    return try execute(
      action, root: root,
      children: { node in try optional { try session.children(of: node) } ?? [] },
      matches: { node, identifier in
        guard try optional({ try session.read(.identifier, of: node) }) == identifier else { return false }

        return try optional { try session.read(.enabled, of: node) } ?? false
      },
      canPick: canPick,
      pick: { try session.perform(.pick, on: $0) },
    )
  }

  static func execute<Node>(
    _ action: Action, root: Node, children: (Node) throws -> [Node],
    matches: (Node, String) throws -> Bool,
    canPick: () throws -> Bool = { true }, pick: (Node) throws -> Void,
  ) throws -> Bool {
    func matching(_ action: Action, in items: [Node]) throws -> Node? {
      try items.first { try matches($0, action.menuIdentifier) }
    }

    func menuItems(in item: Node) throws -> [Node] {
      guard let menu = try children(item).first else { return [] }

      return try children(menu)
    }

    for item in try children(root).reversed() {
      let windowItems = try menuItems(in: item)
      guard try matching(.center, in: windowItems) != nil else { continue }

      let target: Node?
      if action.isDirectWindowMenuAction {
        target = try matching(action, in: windowItems)
      } else {
        var resizeItems: [Node] = []
        for item in windowItems {
          let items = try menuItems(in: item)
          if try matching(.left, in: items) != nil {
            resizeItems = items
            break
          }
        }
        target = try matching(action, in: resizeItems)
      }
      guard let target, try canPick() else { return false }

      try Task.checkCancellation()
      try pick(target)
      return true
    }
    return false
  }

  private static func optional<Value>(_ read: () throws -> Value) throws -> Value? {
    do {
      return try read()
    } catch let failure as AccessibilitySystem.Failure {
      guard failure.kind == .noValue || failure.kind == .attributeUnsupported else { throw failure }

      return nil
    }
  }
}
