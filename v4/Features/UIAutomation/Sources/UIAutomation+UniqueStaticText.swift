import AccessibilitySystem
import AppKit
import ApplicationServices

@MainActor
public extension UIAutomation {
  /// Runs a synchronous caller-supplied effect on the AX worker with a verified
  /// process and AX global point. AX verification and the effect are not atomic.
  /// Returns false for a complete search with no match, or if the effect declines submission.
  /// The effect can revalidate after preparing events and before submitting them.
  static func withVerifiedUniqueStaticText(
    value: String, in application: NSRunningApplication?, expectedWindowID: CGWindowID? = nil,
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .init(),
    effect: @escaping @Sendable (pid_t, CGPoint, () throws -> Void) throws -> Bool,
  ) async throws -> Bool {
    try Task.checkCancellation()
    guard let application, let launchDate = application.launchDate, !application.isTerminated,
          application.processIdentifier > 0, application.processIdentifier != getpid()
    else { throw StaticTextFailure.targetChanged }

    let pid = application.processIdentifier
    return try await accessibility.withApplication(processIdentifier: pid) { session in
      try withVerifiedUniqueStaticText(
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
          _ = try session.firstElement(
            under: window, includingRoot: false, missingChildren: .skipNoValueOrUnsupported, budget: budget,
          ) { element in
            try visit(element)
            return .descend
          }
        },
        role: { try session.read(.role, of: $0) },
        textValue: { element in try optional { try session.read(.textValue, of: element) } },
        parent: session.parent,
        windowContaining: { element in
          guard try session.processIdentifier(of: element) == pid else { return nil }

          return try session.window(containing: element)
        },
        frame: session.frame,
        hit: session.element,
        checkpoint: session.checkpoint,
        effect: { try effect(pid, $0, $1) },
      )
    }
  }
}

extension UIAutomation {
  enum StaticTextFailure: Error {
    case targetChanged, ambiguousMatch, unverifiedHit
  }

  static func withVerifiedUniqueStaticText<Element: Equatable>(
    value: String, isFrontmost: @escaping () -> Bool, focusedWindow: @escaping () throws -> Element?,
    traverse: @escaping (Element, (Element) throws -> Void) throws -> Void,
    role: @escaping (Element) throws -> AccessibilitySystem.Role, textValue: @escaping (Element) throws -> String?,
    parent: @escaping (Element) throws -> Element?, windowContaining: @escaping (Element) throws -> Element?,
    frame: @escaping (Element) throws -> CGRect,
    hit: @escaping (CGPoint) throws -> Element, checkpoint: @escaping () throws -> Void,
    effect: (CGPoint, () throws -> Void) throws -> Bool,
  ) throws -> Bool {
    try checkpoint()
    guard isFrontmost(), let window = try focusedWindow() else { throw StaticTextFailure.targetChanged }

    func matches(_ element: Element) throws -> Bool {
      try role(element) == .staticText && textValue(element) == value
    }

    func uniqueMatch() throws -> Element? {
      var match: Element?
      try traverse(window) { candidate in
        guard try matches(candidate) else { return }
        guard match == nil else { throw StaticTextFailure.ambiguousMatch }

        match = candidate
      }
      return match
    }

    let match = try uniqueMatch()
    guard try focusedWindow() == window, isFrontmost() else { throw StaticTextFailure.targetChanged }

    try checkpoint()
    guard let match else { return false }
    guard let container = try parent(match), container != match, try uniqueMatch() == match else { throw StaticTextFailure.targetChanged }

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
    return try effect(point) {
      try checkpoint()
      guard try focusedWindow() == window, isFrontmost(), try uniqueMatch() == match else { throw StaticTextFailure.targetChanged }

      try verify(frame(match))
    }
  }

  private static func isInterior(_ point: CGPoint, to frame: CGRect) -> Bool {
    [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height, frame.maxX, frame.maxY].allSatisfy(\.isFinite)
      && frame.size.width > 0 && frame.size.height > 0
      && frame.minX < point.x && point.x < frame.maxX && frame.minY < point.y && point.y < frame.maxY
  }
}
