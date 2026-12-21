import AccessibilitySystem
import AppKit
import ApplicationServices
import Carbon

@MainActor
public extension UIAutomation {
  enum StaticTextScope: Sendable {
    case window, sidebar, visibleSidebarRows, sidebarVisibleFirst
  }

  /// Prefers native selection for writable sidebar outlines. Otherwise runs the
  /// supplied click on the AX worker. Verification and the effect are not atomic.
  /// Returns false for a complete search with no match, or if the effect declines submission.
  /// The effect can revalidate after preparing events and before submitting them.
  static func withVerifiedUniqueStaticText(
    value: String, in application: NSRunningApplication?, expectedWindowID: CGWindowID? = nil,
    scope: StaticTextScope = .window, preferredSidebarRow: Int? = nil,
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
      var scan = StaticTextScan(session: session, pid: pid, value: value, scope: scope, budget: budget,
                                preferred: preferredSidebarRow)
      return try StaticTextSearch<AccessibilitySystem.Element>(
        value: value,
        isFrontmost: {
          guard let frontmost = NSWorkspace.shared.frontmostApplication else { return false }

          return frontmost.processIdentifier == pid && frontmost.launchDate == launchDate && !frontmost.isTerminated
        },
        focusedWindow: { try scan.focusedWindow(expectedWindowID) },
        allowOffscreen: scope == .sidebarVisibleFirst,
        traverse: { try scan.traverse($0, offscreen: $1, visit: $2) },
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
      ).run { match, point, verify, recheck in
        let selection = try scan.select(match, point: point, verify: verify, recheck: recheck, claimEffect: claimEffect)
        return try resolveSidebarSelection(selection) {
          guard let point else { return false }

          controlLog.notice("Static text: checking click fallback")
          return try effect(pid, point) {
            try verify()
            guard claimEffect() else { throw CancellationError() }
          }
        }
      }
    }
  }
}

extension UIAutomation {
  private struct StaticTextScan {
    let session: AccessibilitySystem.Session
    let pid: pid_t
    let value: String
    let scope: StaticTextScope
    let budget: AccessibilitySystem.TraversalBudget
    var sidebar: AccessibilitySystem.Element?
    var preferred: Int?
    var pinnedRow: AccessibilitySystem.Element?

    func focusedWindow(_ expectedWindowID: CGWindowID?) throws -> AccessibilitySystem.Element? {
      guard let window = try session.focusedWindow(), try session.read(.role, of: window) == .window,
            try session.processIdentifier(of: window) == pid,
            try optional({ try session.read(.subrole, of: window) }) != NSAccessibility.Subrole.systemDialog
              .rawValue
      else { return nil }

      if let expectedWindowID, try session.windowIDCandidate(for: window) != expectedWindowID { return nil }
      if let focus = try session.focusedElementInApplication() {
        let subrole = try optional { try session.read(.subrole, of: focus) }
        if subrole == kAXSecureTextFieldSubrole as String { return nil }
      }
      return window
    }

    mutating func resolveSidebar(in window: AccessibilitySystem.Element) throws {
      if scope != .window {
        controlLog.notice("Static text: resolving sidebar")
        sidebar = try sidebarOutline(
          in: window,
          previous: sidebar,
          children: session.children,
          role: { try session.read(.role, of: $0) },
          owns: { child, parent, requiredRole in
            if let requiredRole { return try session.verifiedParent(
              of: child,
              role: requiredRole,
              pid: pid,
            ) == parent }
            return try session.processIdentifier(of: child) == pid && session
              .parent(of: child) == parent
          },
        )
        controlLog.notice("Static text: sidebar resolved")
      }
    }

    mutating func traverse(
      _ window: AccessibilitySystem.Element, offscreen: Bool,
      visit: (AccessibilitySystem.Element, String) throws -> Void,
    ) throws {
      try resolveSidebar(in: window)
      let visibleOnly = scope == .visibleSidebarRows || (scope == .sidebarVisibleFirst && !offscreen)
      if offscreen, let sidebar, let index = preferred {
        let row = try session.sidebarRow(at: index, in: sidebar)
        let candidate = try matchingSidebarRow(row, previous: pinnedRow, value: value) { row, receive in
          try session.scanLabels(
            under: row,
            includingRoot: false,
            role: .staticText,
            attribute: .textValue,
            budget: budget,
            visit: receive,
          )
        }
        if let candidate {
          pinnedRow = row
          return try visit(candidate, value)
        }
        // A clean miss switches both verification passes to the whole outline.
        preferred = nil
      }
      // Offscreen matches cannot fall back to a click.
      if offscreen, let sidebar, try !session.supportsSidebarSelection(in: sidebar) { return }
      try session.scanLabels(
        under: sidebar ?? window,
        includingRoot: false,
        role: .staticText,
        attribute: .textValue,
        budget: offscreen ? .sidebarSearch : budget,
        visibleRowsOnly: visibleOnly,
        visit: visit,
      )
    }

    func select(
      _ match: AccessibilitySystem.Element, point: CGPoint?, verify: () throws -> Void,
      recheck: () throws -> Void, claimEffect: () -> Bool,
    ) throws -> AccessibilitySystem.Session.SidebarSelectionResult {
      guard let sidebar else { return .unsupported }

      controlLog.notice("Static text: checking native selection")
      return try session.selectSidebarRow(
        containing: match,
        in: sidebar,
        requireOffscreen: point == nil,
        expectedRowIndex: pinnedRow == nil ? nil : preferred,
        verify: verify,
        canSubmit: {
          try recheck()
          return !IsSecureEventInputEnabled() &&
            CGPreflightPostEventAccess() && AXIsProcessTrusted() &&
            claimEffect()
        },
      )
    }
  }

  static func resolveSidebarSelection(
    _ selection: AccessibilitySystem.Session.SidebarSelectionResult,
    click: () throws -> Bool,
  ) throws -> Bool {
    switch selection {
    case .submitted: true
    case .submittedUnconfirmed: throw StaticTextFailure.submittedUnconfirmed
    case .unchanged: false
    case .unsupported: try click()
    }
  }

  public enum StaticTextFailure: String, Error {
    case targetChanged, ambiguousMatch, unverifiedHit, sidebarUnavailable, submittedUnconfirmed
  }

  static func matchingSidebarRow<Element: Equatable>(
    _ row: Element?, previous: Element?, value: String,
    scan: (Element, (Element, String) throws -> Void) throws -> Void,
  ) throws -> Element? {
    guard previous == nil || previous == row else { throw StaticTextFailure.targetChanged }
    guard let row else { return nil }

    var found: Element?
    try scan(row) { candidate, label in
      guard label == value else { return }
      guard found == nil else { throw StaticTextFailure.ambiguousMatch }

      found = candidate
    }
    if found == nil, previous != nil { throw StaticTextFailure.targetChanged }
    return found
  }

  /// Only the leading scroll pane of a single split view qualifies. Never fall back to content.
  static func sidebarOutline<Element: Equatable>(
    in window: Element, previous: Element?, children: (Element) throws -> [Element],
    role: (Element) throws -> AccessibilitySystem.Role,
    owns: (Element, Element, AccessibilitySystem.Role?) throws -> Bool,
  ) throws -> Element {
    func uniqueChild(of parent: Element, matching expected: AccessibilitySystem.Role) throws -> Element {
      let all = try children(parent)
      // Only request a parent when the candidate is known, never for unrelated siblings.
      let candidates = try all.count == 1 ? all : all.filter { try role($0) == expected }
      guard candidates.count == 1, let child = candidates.first, try owns(
        child,
        parent,
        all.count == 1 ? expected : nil,
      )
      else { throw StaticTextFailure.sidebarUnavailable }

      return child
    }

    let split = try uniqueChild(of: window, matching: .init(rawValue: kAXSplitGroupRole))
    let panes = try children(split)
    guard panes.count > 1, let pane = panes.first, try owns(pane, split, .scrollArea)
    else { throw StaticTextFailure.sidebarUnavailable }

    let outline = try uniqueChild(of: pane, matching: .outline)
    guard previous == nil || previous == outline else { throw StaticTextFailure.sidebarUnavailable }

    return outline
  }

  struct StaticTextSearch<Element: Equatable> {
    let value: String
    let isFrontmost: () -> Bool
    let focusedWindow: () throws -> Element?
    var allowOffscreen = false
    let traverse: (Element, Bool, (Element, String) throws -> Void) throws -> Void
    let role: (Element) throws -> AccessibilitySystem.Role
    let textValue: (Element) throws -> String?
    let parent: (Element) throws -> Element?
    let windowContaining: (Element) throws -> Element?
    let frame: (Element) throws -> CGRect
    let hit: (CGPoint) throws -> Element
    let checkpoint: () throws -> Void

    func run(
      effect: (Element, CGPoint?, () throws -> Void, () throws -> Void) throws -> Bool,
    ) throws -> Bool {
      try checkpoint()
      guard isFrontmost(), let window = try focusedWindow() else { throw StaticTextFailure.targetChanged }

      func matches(_ element: Element) throws -> Bool {
        try role(element) == .staticText && textValue(element) == value
      }

      func uniqueMatch(offscreen: Bool) throws -> Element? {
        var match: Element?
        try traverse(window, offscreen) { candidate, label in
          guard label == value else { return }
          guard match == nil else { throw StaticTextFailure.ambiguousMatch }

          match = candidate
        }
        return match
      }

      var match = try uniqueMatch(offscreen: false)
      let offscreen = allowOffscreen && match == nil
      if offscreen {
        try checkpoint()
        guard try focusedWindow() == window, isFrontmost() else { throw StaticTextFailure.targetChanged }

        match = try uniqueMatch(offscreen: true)
      }
      guard try focusedWindow() == window, isFrontmost() else { throw StaticTextFailure.targetChanged }

      try checkpoint()
      guard let match else {
        controlLog.notice("Static text: no match")
        return false
      }
      guard let container = try parent(match), container != match else { throw StaticTextFailure.targetChanged }

      let targetFrame = offscreen ? nil : try frame(match)
      // AX hit testing takes Float coordinates; verify and submit the same point.
      let point = targetFrame.map { CGPoint(x: CGFloat(Float($0.midX)), y: CGFloat(Float($0.midY))) }
      func verify(_ initialFrame: CGRect? = nil) throws {
        try checkpoint()
        if let point {
          guard try isInterior(point, to: initialFrame ?? frame(match)), try isInterior(point, to: frame(window)),
                try hit(point) == match else { throw StaticTextFailure.unverifiedHit }
        }
        guard try windowContaining(match) == window, try parent(match) == container, try matches(match),
              try focusedWindow() == window, isFrontmost() else { throw StaticTextFailure.targetChanged }

        try checkpoint()
      }

      try verify(targetFrame)
      return try effect(match, point, {
        try checkpoint()
        guard try focusedWindow() == window, isFrontmost(),
              try uniqueMatch(offscreen: offscreen) == match else { throw StaticTextFailure.targetChanged }

        try verify()
      }, { try verify() })
    }
  }

  private static func isInterior(_ point: CGPoint, to frame: CGRect) -> Bool {
    [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height, frame.maxX, frame.maxY].allSatisfy(\.isFinite)
      && frame.size.width > 0 && frame.size.height > 0
      && frame.minX < point.x && point.x < frame.maxX && frame.minY < point.y && point.y < frame.maxY
  }
}
