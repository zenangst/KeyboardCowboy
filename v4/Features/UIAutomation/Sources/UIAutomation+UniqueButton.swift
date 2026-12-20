import AccessibilitySystem
import AppKit
import ApplicationServices
import Carbon
import OSLog

@MainActor
public extension UIAutomation {
  /// Returns false only when the original focused window was searched completely with no match.
  static func pressUniqueButton(
    property: Property, value: String, in application: NSRunningApplication?,
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .controlSearch,
  ) async throws -> Bool {
    try await pressUniqueButton(
      role: .button,
      property: property,
      value: value,
      in: application,
      using: accessibility,
      budget: budget
    )
  }

  /// Matches one exact AX role and property, then verifies that the unique target supports AXPress.
  static func pressUniqueButton(
    role: AccessibilitySystem.Role, property: Property, value: String, in application: NSRunningApplication?,
    expectedWindowID: CGWindowID? = nil,
    inAttachedSheet: Bool = false,
    descriptionSuffix: Bool = false,
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .controlSearch,
  ) async throws -> Bool {
    guard pressableButtonRoles.contains(role),
          !descriptionSuffix ||
          (role.rawValue == kAXMenuButtonRole && property == .description && expectedWindowID != nil)
    else { throw ButtonFailure.invalidPredicate }

    return try await pressUniqueButton(
      matchingRole: role,
      property: property,
      value: value,
      in: application,
      expectedWindowID: expectedWindowID,
      inAttachedSheet: inAttachedSheet,
      descriptionSuffix: descriptionSuffix,
      using: accessibility,
      budget: budget
    )
  }

  /// Matches one exact property across all roles. A unique match must still be
  /// a verified button or, for descriptions, a pressable checkbox.
  static func pressUniqueButton(
    matchingAnyRoleBy property: Property, value: String, in application: NSRunningApplication?,
    expectedWindowID: CGWindowID? = nil,
    alternativeTitles: [String] = [],
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .controlSearch,
  ) async throws -> Bool {
    guard alternativeTitles.isEmpty || (property == .title && expectedWindowID != nil &&
      alternativeTitles
      .allSatisfy { !$0.utf8.contains(0) && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    else { throw ButtonFailure.invalidPredicate }

    return try await pressUniqueButton(
      matchingRole: nil,
      property: property,
      value: value,
      in: application,
      expectedWindowID: expectedWindowID,
      alternativeTitles: alternativeTitles,
      using: accessibility,
      budget: budget
    )
  }

  private static func pressUniqueButton(
    matchingRole: AccessibilitySystem.Role?, property: Property, value: String, in application: NSRunningApplication?,
    expectedWindowID: CGWindowID?, inAttachedSheet: Bool = false,
    descriptionSuffix: Bool = false, alternativeTitles: [String] = [],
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
    return try await controlSearch(accessibility, pid: pid) { session in
      var sheet: AccessibilitySystem.Element?
      return try pressUniqueButton(
        matchingRole: matchingRole, value: value, property: property, descriptionSuffix: descriptionSuffix,
        alternativeTitles: alternativeTitles,
        isFrontmost: {
          guard let frontmost = NSWorkspace.shared.frontmostApplication else { return false }

          return frontmost.processIdentifier == pid && frontmost.launchDate == launchDate && !frontmost.isTerminated
        },
        focusedWindow: {
          guard let window = try session.focusedWindow(), try session.read(.role, of: window) == .window,
                try session.processIdentifier(of: window) == pid else { return nil }

          if let expectedWindowID, try session.windowIDCandidate(for: window) != expectedWindowID { return nil }
          if inAttachedSheet {
            let sheets = try session.attachedSheets(of: window)
            guard expectedWindowID != nil, sheets.count == 1, let current = sheets.first,
                  sheet == nil || sheet == current, try session.parent(of: current) == window,
                  try session.processIdentifier(of: current) == pid else { return nil }

            sheet = current
          }

          return window
        },
        traverse: { window, includingRoot, visit in
          try session.scanLabels(
            under: sheet ?? window,
            includingRoot: includingRoot,
            role: matchingRole,
            attribute: property.attribute,
            budget: budget,
            visit: visit
          )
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
        press: {
          guard !inAttachedSheet || !IsSecureEventInputEnabled() else { throw ButtonFailure.targetChanged }

          try session.perform(.press, on: $0)
        },
      )
    }
  }
}

extension UIAutomation {
  private static let pressableButtonRoles: Set<AccessibilitySystem.Role> = [
    .button, .init(rawValue: kAXRadioButtonRole), .init(rawValue: kAXPopUpButtonRole),
    .init(rawValue: kAXMenuButtonRole),
  ]

  static let controlLog = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "UIElement")

  static func controlSearch(
    _ client: AccessibilitySystem.Client,
    pid: pid_t,
    operation: @escaping @Sendable (AccessibilitySystem.Session) throws -> Bool
  ) async throws
    -> Bool {
    do {
      return try await client.withApplication(processIdentifier: pid, operation)
    } catch let error as ButtonFailure {
      controlLog.error("Button: \(error.rawValue, privacy: .public)")
      throw error
    } catch let error as StaticTextFailure {
      controlLog.error("Static text: \(error.rawValue, privacy: .public)")
      throw error
    }
  }

  enum ButtonFailure: String, Error {
    case invalidPredicate, targetChanged, ambiguousMatch, unsupportedRole, disabled, missingPress
  }

  static func pressUniqueButton<Element: Equatable>(
    matchingRole: AccessibilitySystem.Role?, value: String, property: Property = .title,
    descriptionSuffix: Bool = false, alternativeTitles: [String] = [],
    isFrontmost: () -> Bool,
    focusedWindow: () throws -> Element?,
    traverse: (Element, Bool, (Element, String) throws -> Void) throws -> Void,
    role: @escaping (Element) throws -> AccessibilitySystem.Role, text: @escaping (Element) throws -> String?,
    windowContaining: (Element) throws -> Element?, enabled: (Element) throws -> Bool,
    supportsPress: (Element) throws -> Bool, checkpoint: () throws -> Void,
    press: (Element) throws -> Void,
  ) throws -> Bool {
    try checkpoint()
    guard isFrontmost(), let window = try focusedWindow() else { throw ButtonFailure.targetChanged }

    func uniqueMatch() throws -> (element: Element, role: AccessibilitySystem.Role, label: String)? {
      var match: (element: Element, role: AccessibilitySystem.Role, label: String)?
      try traverse(window, matchingRole == nil) { candidate, label in
        guard descriptionSuffix ? label.hasSuffix(value) : label == value || alternativeTitles.contains(label)
        else { return }
        guard match == nil else { throw ButtonFailure.ambiguousMatch }

        match = try (candidate, matchingRole ?? role(candidate), label)
      }
      return match
    }

    let match = try uniqueMatch()
    guard try focusedWindow() == window, isFrontmost() else { throw ButtonFailure.targetChanged }

    try checkpoint()
    guard let match else {
      controlLog.info("Button: no match")
      return false
    }
    guard let current = try uniqueMatch(), current == match else { throw ButtonFailure.targetChanged }

    let target = match.element
    let wildcardCheckBox = matchingRole == nil && property == .description && match.role.rawValue == kAXCheckBoxRole
    guard pressableButtonRoles.contains(match.role) || wildcardCheckBox else { throw ButtonFailure.unsupportedRole }
    guard try windowContaining(target) == window, try text(target) == match.label,
          try role(target) == match.role else { throw ButtonFailure.targetChanged }
    guard try enabled(target) else { throw ButtonFailure.disabled }
    guard try supportsPress(target) else { throw ButtonFailure.missingPress }
    guard try focusedWindow() == window, isFrontmost() else { throw ButtonFailure.targetChanged }

    try checkpoint()
    try press(target)
    return true
  }
}
