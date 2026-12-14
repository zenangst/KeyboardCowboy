import AccessibilitySystem
import AppKit
import ApplicationServices

@MainActor
public extension UIAutomation {
  /// Returns false only when the original focused window was searched completely with no match.
  static func pressUniqueButton(
    property: Property, value: String, in application: NSRunningApplication?,
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .init(),
  ) async throws -> Bool {
    try await pressUniqueButton(role: .button, property: property, value: value, in: application,
                                using: accessibility, budget: budget)
  }

  /// Matches one exact AX role and property, then verifies that the unique target supports AXPress.
  static func pressUniqueButton(
    role: AccessibilitySystem.Role, property: Property, value: String, in application: NSRunningApplication?,
    expectedWindowID: CGWindowID? = nil,
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .init(),
  ) async throws -> Bool {
    guard pressableButtonRoles.contains(role) else { throw ButtonFailure.invalidPredicate }

    return try await pressUniqueButton(matchingRole: role, property: property, value: value, in: application,
                                       expectedWindowID: expectedWindowID, using: accessibility, budget: budget)
  }

  /// Matches one exact property across all roles. A unique match must still be
  /// a verified button; matches on other roles block a press.
  static func pressUniqueButton(
    matchingAnyRoleBy property: Property, value: String, in application: NSRunningApplication?,
    expectedWindowID: CGWindowID? = nil,
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .init(),
  ) async throws -> Bool {
    try await pressUniqueButton(matchingRole: nil, property: property, value: value, in: application,
                                expectedWindowID: expectedWindowID, using: accessibility, budget: budget)
  }

  private static func pressUniqueButton(
    matchingRole: AccessibilitySystem.Role?, property: Property, value: String, in application: NSRunningApplication?,
    expectedWindowID: CGWindowID?,
    using accessibility: AccessibilitySystem.Client, budget: AccessibilitySystem.TraversalBudget,
  ) async throws -> Bool {
    guard property == .title || property == .identifier || property == .description,
          value.contains(where: { !$0.isWhitespace }), !value.utf8.contains(0)
    else {
      throw ButtonFailure.invalidPredicate
    }

    try Task.checkCancellation()
    guard let application, let launchDate = application.launchDate, !application.isTerminated,
          application.processIdentifier > 0, application.processIdentifier != getpid()
    else {
      throw ButtonFailure.targetChanged
    }

    let pid = application.processIdentifier
    return try await accessibility.withApplication(processIdentifier: pid) { session in
      try pressUniqueButton(
        matchingRole: matchingRole, value: value,
        isFrontmost: {
          guard let frontmost = NSWorkspace.shared.frontmostApplication else { return false }

          return frontmost.processIdentifier == pid && frontmost.launchDate == launchDate && !frontmost.isTerminated
        },
        focusedWindow: {
          guard let window = try session.focusedWindow(), try session.read(.role, of: window) == .window,
                try session.processIdentifier(of: window) == pid else { return nil }

          if let expectedWindowID, try session.windowIDCandidate(for: window) != expectedWindowID { return nil }

          return window
        },
        traverse: { window, includingRoot, visit in
          // AXChildren may be absent on a leaf. Other read errors and budget exhaustion abort the search.
          _ = try session.firstElement(
            under: window, includingRoot: includingRoot, missingChildren: .skipNoValueOrUnsupported, budget: budget,
          ) { element in
            try visit(element)
            return .descend
          }
        },
        role: { try session.read(.role, of: $0) },
        text: { element in try optional { try session.read(property.attribute, of: element) } },
        windowContaining: { element in
          guard try session.processIdentifier(of: element) == pid else { return nil }

          return try session.window(containing: element)
        },
        enabled: { try session.read(.enabled, of: $0) },
        supportsPress: { try session.actionNames(on: $0).contains(kAXPressAction) },
        checkpoint: session.checkpoint,
        press: { try session.perform(.press, on: $0) },
      )
    }
  }
}

extension UIAutomation {
  private static let pressableButtonRoles: Set<AccessibilitySystem.Role> = [
    .button, .init(rawValue: kAXRadioButtonRole), .init(rawValue: kAXPopUpButtonRole), .init(rawValue: kAXMenuButtonRole),
  ]

  enum ButtonFailure: Error {
    case invalidPredicate, targetChanged, ambiguousMatch, unverifiedButton
  }

  static func pressUniqueButton<Element: Equatable>(
    matchingRole: AccessibilitySystem.Role?, value: String,
    isFrontmost: () -> Bool,
    focusedWindow: () throws -> Element?,
    traverse: (Element, Bool, (Element) throws -> Void) throws -> Void,
    role: @escaping (Element) throws -> AccessibilitySystem.Role, text: @escaping (Element) throws -> String?,
    windowContaining: (Element) throws -> Element?, enabled: (Element) throws -> Bool,
    supportsPress: (Element) throws -> Bool, checkpoint: () throws -> Void,
    press: (Element) throws -> Void,
  ) throws -> Bool {
    try checkpoint()
    guard isFrontmost(), let window = try focusedWindow() else { throw ButtonFailure.targetChanged }

    func uniqueMatch() throws -> (element: Element, role: AccessibilitySystem.Role)? {
      var match: (element: Element, role: AccessibilitySystem.Role)?
      try traverse(window, matchingRole == nil) { candidate in
        if let matchingRole, try role(candidate) != matchingRole { return }
        guard try text(candidate) == value else { return }
        guard match == nil else { throw ButtonFailure.ambiguousMatch }

        match = try (candidate, matchingRole ?? role(candidate))
      }
      return match
    }

    let match = try uniqueMatch()
    guard try focusedWindow() == window, isFrontmost() else { throw ButtonFailure.targetChanged }

    try checkpoint()
    guard let match else { return false }
    guard let current = try uniqueMatch(), current == match else { throw ButtonFailure.targetChanged }

    let target = match.element
    guard pressableButtonRoles.contains(match.role), try windowContaining(target) == window,
          try text(target) == value, try enabled(target), try supportsPress(target),
          try role(target) == match.role else { throw ButtonFailure.unverifiedButton }
    guard try focusedWindow() == window, isFrontmost() else { throw ButtonFailure.targetChanged }

    try checkpoint()
    try press(target)
    return true
  }
}
