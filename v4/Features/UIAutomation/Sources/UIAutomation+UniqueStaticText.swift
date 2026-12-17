import AccessibilitySystem
import AppKit
import ApplicationServices
import Carbon

@MainActor
public extension UIAutomation {
  /// Prefers native selection for writable sidebar outlines. Otherwise runs the
  /// supplied click on the AX worker. Verification and the effect are not atomic.
  /// Returns false for a complete search with no match, or if the effect declines submission.
  /// The effect can revalidate after preparing events and before submitting them.
  static func withVerifiedUniqueStaticText(
    value: String, in application: NSRunningApplication?, expectedWindowID: CGWindowID? = nil,
    inSidebar: Bool = false,
    claimEffect: @escaping @Sendable () -> Bool = { true },
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .controlSearch,
    effect: @escaping @Sendable (pid_t, CGPoint, () throws -> Void) throws -> Bool,
  ) async throws -> Bool {
    try Task.checkCancellation()
    guard let application, let launchDate = application.launchDate, !application.isTerminated,
          application.processIdentifier > 0, application.processIdentifier != getpid()
    else { throw StaticTextFailure.targetChanged }

    let pid = application.processIdentifier
    return try await controlSearch(accessibility, pid: pid) { session in
      var sidebar: AccessibilitySystem.Element?
      return try withVerifiedUniqueStaticText(
        value: value,
        isFrontmost: {
          guard let frontmost = NSWorkspace.shared.frontmostApplication else { return false }

          return frontmost.processIdentifier == pid && frontmost.launchDate == launchDate && !frontmost.isTerminated
        },
        focusedWindow: {
          guard let window = try session.focusedWindow(), try session.read(.role, of: window) == .window,
                try session.processIdentifier(of: window) == pid,
                try optional({ try session.read(.subrole, of: window) }) != NSAccessibility.Subrole.systemDialog.rawValue
          else { return nil }

          if let expectedWindowID, try session.windowIDCandidate(for: window) != expectedWindowID { return nil }
          if let focus = try session.focusedElementInApplication(),
             try optional({ try session.read(.subrole, of: focus) }) == kAXSecureTextFieldSubrole as String
          {
            return nil
          }

          return window
        },
        traverse: { window, visit in
          if inSidebar {
            controlLog.notice("Static text: resolving sidebar")
            sidebar = try sidebarOutline(in: window, previous: sidebar, children: session.children, role: { try session.read(.role, of: $0) },
                                         owns: { child, parent in
                                           try session.processIdentifier(of: child) == pid && session.parent(of: child) == parent
                                         })
            controlLog.notice("Static text: sidebar resolved")
          }
          try session.scanLabels(under: sidebar ?? window, includingRoot: false, role: .staticText,
                                 attribute: .textValue, budget: budget, visit: visit)
        },
        role: { try session.read(.role, of: $0) },
        textValue: { element in try optional { try session.read(.textValue, of: element) } },
        parent: session.parent,
        windowContaining: { element in
          guard try session.processIdentifier(of: element) == pid else { return nil }

          return try session.window(containing: element)
        },
        frame: session.frame,
        hit: { point in
          controlLog.notice("Static text: hit testing")
          return try session.element(at: point)
        },
        checkpoint: session.checkpoint,
        effect: { match, point, verify, recheck in
          if let sidebar {
            controlLog.notice("Static text: verified hit, checking native selection")
            let selected = try session.selectSidebarRow(containing: match, in: sidebar, verify: verify, canSubmit: {
              try recheck()
              return !IsSecureEventInputEnabled() && CGPreflightPostEventAccess() && AXIsProcessTrusted() && claimEffect()
            })
            if let selected {
              controlLog.notice("Static text: native selection changed: \(selected, privacy: .public)")
              return selected
            }
          }
          controlLog.notice("Static text: checking click fallback")
          return try effect(pid, point) {
            try verify()
            guard claimEffect() else { throw CancellationError() }
          }
        },
      )
    }
  }
}

extension UIAutomation {
  enum StaticTextFailure: String, Error {
    case targetChanged, ambiguousMatch, unverifiedHit, sidebarUnavailable
  }

  /// Only the leading scroll pane of a single split view qualifies. Never fall back to content.
  static func sidebarOutline<Element: Equatable>(
    in window: Element, previous: Element?, children: (Element) throws -> [Element],
    role: (Element) throws -> AccessibilitySystem.Role, owns: (Element, Element) throws -> Bool,
  ) throws -> Element {
    let splits = try children(window).filter { try role($0).rawValue == kAXSplitGroupRole }
    guard splits.count == 1, let split = splits.first, try owns(split, window) else { throw StaticTextFailure.sidebarUnavailable }

    let panes = try children(split)
    guard panes.count > 1, let pane = panes.first, try role(pane) == .scrollArea, try owns(pane, split)
    else { throw StaticTextFailure.sidebarUnavailable }

    let outlines = try children(pane).filter { try role($0) == .outline }
    guard outlines.count == 1, let outline = outlines.first, try owns(outline, pane),
          previous == nil || previous == outline else { throw StaticTextFailure.sidebarUnavailable }

    return outline
  }

  static func withVerifiedUniqueStaticText<Element: Equatable>(
    value: String, isFrontmost: @escaping () -> Bool, focusedWindow: @escaping () throws -> Element?,
    traverse: @escaping (Element, (Element, String) throws -> Void) throws -> Void,
    role: @escaping (Element) throws -> AccessibilitySystem.Role, textValue: @escaping (Element) throws -> String?,
    parent: @escaping (Element) throws -> Element?, windowContaining: @escaping (Element) throws -> Element?,
    frame: @escaping (Element) throws -> CGRect,
    hit: @escaping (CGPoint) throws -> Element, checkpoint: @escaping () throws -> Void,
    effect: (Element, CGPoint, () throws -> Void, () throws -> Void) throws -> Bool,
  ) throws -> Bool {
    try checkpoint()
    guard isFrontmost(), let window = try focusedWindow() else { throw StaticTextFailure.targetChanged }

    func matches(_ element: Element) throws -> Bool {
      try role(element) == .staticText && textValue(element) == value
    }

    func uniqueMatch() throws -> Element? {
      var match: Element?
      try traverse(window) { candidate, label in
        guard label == value else { return }
        guard match == nil else { throw StaticTextFailure.ambiguousMatch }

        match = candidate
      }
      return match
    }

    let match = try uniqueMatch()
    guard try focusedWindow() == window, isFrontmost() else { throw StaticTextFailure.targetChanged }

    try checkpoint()
    guard let match else {
      controlLog.notice("Static text: no match")
      return false
    }
    guard let container = try parent(match), container != match else { throw StaticTextFailure.targetChanged }

    let targetFrame = try frame(match)
    // AX hit testing takes Float coordinates; verify and submit the same point.
    let point = CGPoint(x: CGFloat(Float(targetFrame.midX)), y: CGFloat(Float(targetFrame.midY)))
    func verify(_ targetFrame: CGRect) throws {
      try checkpoint()
      guard isInterior(point, to: targetFrame), try isInterior(point, to: frame(window)),
            try hit(point) == match else { throw StaticTextFailure.unverifiedHit }
      guard try windowContaining(match) == window, try parent(match) == container, try matches(match),
            try focusedWindow() == window, isFrontmost() else { throw StaticTextFailure.targetChanged }

      try checkpoint()
    }

    try verify(targetFrame)
    return try effect(match, point, {
      try checkpoint()
      guard try focusedWindow() == window, isFrontmost(), try uniqueMatch() == match else { throw StaticTextFailure.targetChanged }

      try verify(frame(match))
    }, { try verify(frame(match)) })
  }

  private static func isInterior(_ point: CGPoint, to frame: CGRect) -> Bool {
    [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height, frame.maxX, frame.maxY].allSatisfy(\.isFinite)
      && frame.size.width > 0 && frame.size.height > 0
      && frame.minX < point.x && point.x < frame.maxX && frame.minY < point.y && point.y < frame.maxY
  }
}
