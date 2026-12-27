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
      budget: budget,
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
      .init(matchingRole: role, value: value, property: property, descriptionSuffix: descriptionSuffix),
      in: application, expectedWindowID: expectedWindowID, inAttachedSheet: inAttachedSheet,
      using: accessibility,
      budget: budget,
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
      .init(matchingRole: nil, value: value, property: property, alternativeTitles: alternativeTitles),
      in: application, expectedWindowID: expectedWindowID,
      using: accessibility,
      budget: budget,
    )
  }

  private static func pressUniqueButton(
    _ predicate: ButtonPredicate, in application: NSRunningApplication?,
    expectedWindowID: CGWindowID?, inAttachedSheet: Bool = false,
    using accessibility: AccessibilitySystem.Client, budget: AccessibilitySystem.TraversalBudget,
  ) async throws -> Bool {
    let property = predicate.property
    try predicate.validate()
    try Task.checkCancellation()
    guard let application, let launchDate = application.launchDate, !application.isTerminated,
          application.processIdentifier > 0, application.processIdentifier != getpid()
    else {
      throw ButtonFailure.targetChanged
    }

    let pid = application.processIdentifier
    return try await controlSearch(accessibility, pid: pid) { session in
      var sheet: AccessibilitySystem.Element?
      return try ButtonSearch<AccessibilitySystem.Element>(
        predicate: predicate,
        isFrontmost: {
          guard let frontmost = NSWorkspace.shared.frontmostApplication else { return false }

          return frontmost.processIdentifier == pid && frontmost.launchDate == launchDate && !frontmost.isTerminated
        },
        focusedWindow: {
          try buttonWindow(
            session, pid: pid, expectedWindowID: expectedWindowID, attached: inAttachedSheet, sheet: &sheet,
          )
        },
        traverse: { window, includingRoot, visit in
          try session.scanLabels(
            under: sheet ?? window,
            includingRoot: includingRoot,
            role: predicate.matchingRole,
            attribute: property.attribute,
            budget: budget,
            visit: visit,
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
      ).run()
    }
  }
}

extension UIAutomation {
  private static func buttonWindow(
    _ session: AccessibilitySystem.Session, pid: pid_t, expectedWindowID: CGWindowID?, attached: Bool,
    sheet: inout AccessibilitySystem.Element?,
  ) throws -> AccessibilitySystem.Element? {
    guard let window = try session.focusedWindow(), try session.read(.role, of: window) == .window,
          try session.processIdentifier(of: window) == pid else { return nil }

    if let expectedWindowID, try session.windowIDCandidate(for: window) != expectedWindowID { return nil }
    if attached {
      let sheets = try session.attachedSheets(of: window)
      guard expectedWindowID != nil, sheets.count == 1, let current = sheets.first,
            sheet == nil || sheet == current, try session.parent(of: current) == window,
            try session.processIdentifier(of: current) == pid else { return nil }

      sheet = current
    }

    return window
  }

  struct ButtonPredicate: Sendable {
    let matchingRole: AccessibilitySystem.Role?
    let value: String
    var property: Property = .title
    var descriptionSuffix = false
    var alternativeTitles: [String] = []

    func validate() throws {
      guard property == .title || property == .identifier || property == .description,
            value.contains(where: { !$0.isWhitespace }), !value.utf8.contains(0)
      else {
        throw ButtonFailure.invalidPredicate
      }
    }
  }

  struct ButtonMatch<Element: Equatable>: Equatable {
    let element: Element
    let role: AccessibilitySystem.Role
    let label: String
  }

  private static let pressableButtonRoles: Set<AccessibilitySystem.Role> = [
    .button, .init(rawValue: kAXRadioButtonRole), .init(rawValue: kAXPopUpButtonRole),
    .init(rawValue: kAXMenuButtonRole),
  ]

  static let controlLog = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "UIElement")

  static func controlSearch(
    _ client: AccessibilitySystem.Client,
    pid: pid_t,
    operation: @escaping @Sendable (AccessibilitySystem.Session) throws -> Bool,
  ) async throws -> Bool {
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

  struct ButtonSearch<Element: Equatable> {
    let predicate: ButtonPredicate
    let isFrontmost: () -> Bool
    let focusedWindow: () throws -> Element?
    let traverse: (Element, Bool, (Element, String) throws -> Void) throws -> Void
    let role: (Element) throws -> AccessibilitySystem.Role
    let text: (Element) throws -> String?
    let windowContaining: (Element) throws -> Element?
    let enabled: (Element) throws -> Bool
    let supportsPress: (Element) throws -> Bool
    let checkpoint: () throws -> Void
    let press: (Element) throws -> Void

    private func uniqueButtonMatch(in window: Element) throws -> ButtonMatch<Element>? {
      let matchingRole = predicate.matchingRole
      let value = predicate.value
      var match: ButtonMatch<Element>?
      try traverse(window, matchingRole == nil) { candidate, label in
        guard predicate.descriptionSuffix ? label.hasSuffix(value) : label == value || predicate.alternativeTitles
          .contains(label)
        else {
          return
        }
        guard match == nil else { throw ButtonFailure.ambiguousMatch }

        match = try ButtonMatch(element: candidate, role: matchingRole ?? role(candidate), label: label)
      }
      return match
    }

    func run() throws -> Bool {
      try checkpoint()
      guard isFrontmost(), let window = try focusedWindow() else { throw ButtonFailure.targetChanged }

      let match = try uniqueButtonMatch(in: window)
      guard try focusedWindow() == window, isFrontmost() else { throw ButtonFailure.targetChanged }

      try checkpoint()
      guard let match else {
        controlLog.info("Button: no match")
        return false
      }
      guard try uniqueButtonMatch(in: window) == match else { throw ButtonFailure.targetChanged }

      try verifyButtonTarget(match, window: window)
      try checkpoint()
      try press(match.element)
      return true
    }

    private func verifyButtonTarget(_ match: ButtonMatch<Element>, window: Element) throws {
      let wildcardCheckBox = predicate.matchingRole == nil && predicate.property == .description && match.role
        .rawValue == kAXCheckBoxRole
      guard pressableButtonRoles.contains(match.role) || wildcardCheckBox else { throw ButtonFailure.unsupportedRole }
      guard try windowContaining(match.element) == window, try text(match.element) == match.label,
            try role(match.element) == match.role else { throw ButtonFailure.targetChanged }
      guard try enabled(match.element) else { throw ButtonFailure.disabled }
      guard try supportsPress(match.element) else { throw ButtonFailure.missingPress }
      guard try focusedWindow() == window, try windowContaining(match.element) == window,
            isFrontmost() else { throw ButtonFailure.targetChanged }
    }
  }
}
