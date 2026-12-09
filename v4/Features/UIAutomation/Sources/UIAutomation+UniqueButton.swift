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
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .init(),
  ) async throws -> Bool {
    guard [kAXButtonRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole].contains(role.rawValue),
          property == .title || property == .identifier || property == .description,
          value.contains(where: { !$0.isWhitespace }), !value.utf8.contains(0)
    else {
      throw ButtonFailure.invalidPredicate
    }
    guard let application, let launchDate = application.launchDate, !application.isTerminated,
          application.processIdentifier > 0, application.processIdentifier != getpid()
    else {
      throw ButtonFailure.targetChanged
    }

    let pid = application.processIdentifier
    return try await accessibility.withApplication(processIdentifier: pid) { session in
      func matches(_ element: AccessibilitySystem.Element) throws -> Bool {
        guard try session.read(.role, of: element) == role else { return false }

        return try optional { try session.read(property.attribute, of: element) } == value
      }

      return try pressUniqueButton(
        isFrontmost: {
          guard let frontmost = NSWorkspace.shared.frontmostApplication else { return false }

          return frontmost.processIdentifier == pid && frontmost.launchDate == launchDate && !frontmost.isTerminated
        },
        focusedWindow: {
          guard let window = try session.focusedWindow(), try session.read(.role, of: window) == .window,
                try session.processIdentifier(of: window) == pid else { return nil }

          return window
        },
        search: { window, record in
          // AXChildren may be absent on a leaf. Other read errors and budget exhaustion abort the search.
          _ = try session.firstElement(
            under: window, includingRoot: false, missingChildren: .skipNoValueOrUnsupported, budget: budget,
          ) { element in
            if try matches(element) { try record(element) }
            return .descend
          }
        },
        verify: { window, target in
          try session.processIdentifier(of: target) == pid
            && session.window(containing: target) == window
            && matches(target)
            && session.read(.enabled, of: target)
            && session.actionNames(on: target).contains(kAXPressAction)
        },
        press: { try session.perform(.press, on: $0) },
      )
    }
  }
}

extension UIAutomation {
  enum ButtonFailure: Error {
    case invalidPredicate, targetChanged, ambiguousMatch, unverifiedButton
  }

  static func pressUniqueButton<Element: Equatable>(
    isFrontmost: () -> Bool,
    focusedWindow: () throws -> Element?,
    search: (Element, (Element) throws -> Void) throws -> Void,
    verify: (Element, Element) throws -> Bool,
    press: (Element) throws -> Void,
  ) throws -> Bool {
    guard isFrontmost(), let window = try focusedWindow() else { throw ButtonFailure.targetChanged }

    func uniqueMatch() throws -> Element? {
      var match: Element?
      try search(window) { candidate in
        guard match == nil else { throw ButtonFailure.ambiguousMatch }

        match = candidate
      }
      return match
    }

    let match = try uniqueMatch()
    guard try focusedWindow() == window, isFrontmost() else { throw ButtonFailure.targetChanged }
    guard let match else { return false }
    guard try uniqueMatch() == match else { throw ButtonFailure.targetChanged }
    guard try verify(window, match) else { throw ButtonFailure.unverifiedButton }
    guard try focusedWindow() == window, isFrontmost() else { throw ButtonFailure.targetChanged }

    try press(match)
    return true
  }
}
