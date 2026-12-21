import AccessibilitySystem
import AppKit

@MainActor
public extension SystemCommand {
  /// Dismisses one notification or expands a collapsed stack without clearing it.
  static func dismissNotification() async throws -> Bool {
    try await performNotification(.dismiss)
  }

  static func openNotification() async throws -> Bool {
    try await performNotification(.open)
  }

  static func openNotificationDetails() async throws -> Bool {
    try await performNotification(.details)
  }

  private static func performNotification(_ mode: Operation.Notification.Mode) async throws -> Bool {
    try Task.checkCancellation()
    let applications = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui")
      .filter { !$0.isTerminated }
    guard applications.count == 1, let app = applications.first else { return false }

    return try await AccessibilitySystem.Client().withApplication(processIdentifier: app.processIdentifier) { session in
      try Operation.Notification.perform(in: session, mode: mode)
    }
  }
}

extension Operation {
  enum Notification {
    enum Mode { case open, details, dismiss }

    static func perform(in session: AccessibilitySystem.Session, mode: Mode) throws -> Bool {
      let open = mode != .dismiss
      for window in try session.windows() {
        var action: String?
        let target = try session.firstElement(
          under: window, includingRoot: true, missingChildren: .skipNoValueOrUnsupported,
        ) { element in
          let role = open ? try optionalLabel { try session.read(.subrole, of: element) } : try? session.read(
            .subrole,
            of: element,
          )
          guard let subrole = role,
                isNotification(subrole) || isStack(subrole) else { return .descend }

          if open {
            guard isNotification(subrole), try isVisible(element, in: session) else { return .descend }

            return .match
          }
          let names: [String]
          do {
            names = try session.actionNames(on: element)
          } catch let error as AccessibilitySystem.Failure where isUnavailableAction(error) {
            return .descend
          }
          action = dismissOrExpandAction(subrole: subrole, names: names)
          return action == nil ? .descend : .match
        }
        guard let target else { continue }

        if open {
          guard let first = try openTarget(target, mode: mode, in: session),
                let verified = try openTarget(target, mode: mode, in: session), first == verified,
                try isVisible(target, in: session) else { return false }

          try session.perform(.advertised(verified.action), on: verified.element)
        } else if let action {
          try session.perform(.advertised(action), on: target)
        }
        return true
      }
      return false
    }

    static func directAction(subrole: String, names: [String]) -> String? {
      isNotification(subrole) && names.contains("AXPress") ? "AXPress" : nil
    }

    static func detailsAction(subrole: String, names: [String]) -> String? {
      guard isNotification(subrole) else { return nil }

      let labels = names.map { $0.prefix(while: { $0 != "\n" }) }
      if let options = labels.firstIndex(of: "Name:Options") { return names[options] }
      // Notification Center exposes the response buttons by expanding the alert.
      if labels.contains("Name:Hide Details") { return nil }
      if let details = labels.firstIndex(of: "Name:Show Details"), hasResponseLabel(in: labels) {
        return names[details]
      }
      return menuOrPress(in: names)
    }

    static func menuOrPress(in names: [String]) -> String? {
      if names.contains("AXShowMenu") { return "AXShowMenu" }
      return names.contains("AXPress") ? "AXPress" : nil
    }

    static func isOptionsControl(role: String, label: @autoclosure () throws -> String?) rethrows -> Bool {
      guard ["AXMenuButton", "AXPopUpButton", "AXButton"].contains(role) else { return false }

      return try label() == "Options"
    }

    private static func optionalLabel(_ read: () throws -> String) throws -> String? {
      do {
        return try read()
      } catch let error as AccessibilitySystem.Failure where isUnavailableLabel(error) { return nil }
    }

    private static func isUnavailableAction(_ error: AccessibilitySystem.Failure) -> Bool {
      [.actionUnsupported, .attributeUnsupported, .noValue].contains(error.kind)
    }

    private static func isUnavailableLabel(_ error: AccessibilitySystem.Failure) -> Bool {
      [.attributeUnsupported, .noValue].contains(error.kind)
    }

    private static func hasResponseLabel(in labels: [Substring]) -> Bool {
      labels.contains { $0.hasPrefix("Name:") && $0 != "Name:Show Details" && $0 != "Name:Close" }
    }

    private static func openTarget(
      _ notification: AccessibilitySystem.Element,
      mode: Mode,
      in session: AccessibilitySystem.Session,
    ) throws -> (element: AccessibilitySystem.Element, action: String)? {
      let subrole = try session.read(.subrole, of: notification)
      guard isNotification(subrole), try session.read(.enabled, of: notification) else { return nil }

      if mode == .open {
        let names = try session.actionNames(on: notification)
        return directAction(subrole: subrole, names: names).map { (notification, $0) }
      }
      let options = try session.firstElement(
        under: notification,
        includingRoot: false,
        missingChildren: .skipNoValueOrUnsupported,
      ) { child in
        if let role = try optionalLabel({ try session.read(.subrole, of: child) }),
           isNotification(role) || isStack(role) { return .prune }
        let role = try session.read(.role, of: child).rawValue
        if try hasOptionsControl(role: role, element: child, in: session) {
          return .match
        }
        return .descend
      }
      if let options {
        guard try session.read(.enabled, of: options) else { return nil }

        let action = try menuOrPress(in: session.actionNames(on: options))
        return action.map { (options, $0) }
      }
      let names = try session.actionNames(on: notification)
      guard let action = detailsAction(subrole: subrole, names: names) else { return nil }

      return (notification, action)
    }

    private static func hasOptionsControl(
      role: String,
      element: AccessibilitySystem.Element,
      in session: AccessibilitySystem.Session,
    ) throws -> Bool {
      try isOptionsControl(role: role, label: optionalLabel { try session.read(.title, of: element) }) ||
        isOptionsControl(
          role: role,
          label: optionalLabel { try session.read(.accessibilityDescription, of: element) },
        )
    }

    private static func isVisible(
      _ target: AccessibilitySystem.Element,
      in session: AccessibilitySystem.Session,
    ) throws -> Bool {
      let frame = try session.frame(of: target)
      guard !frame.isEmpty,
            var hit = try? session.element(at: CGPoint(x: frame.midX, y: frame.midY)) else { return false }

      for _ in 0 ..< 16 {
        if hit == target { return true }
        guard let parent = try session.parent(of: hit) else { return false }

        hit = parent
      }
      return false
    }

    static func isNotification(_ subrole: String) -> Bool {
      subrole == "AXNotificationCenterAlert" || subrole == "AXNotificationCenterBanner"
    }

    static func isStack(_ subrole: String) -> Bool {
      subrole == "AXNotificationCenterAlertStack" || subrole == "AXNotificationCenterBannerStack"
    }

    static func closeAction(in names: [String]) -> String? {
      names.first { $0 == "AXClose" || $0.split(separator: "\n", maxSplits: 1).first == "Name:Close" }
    }

    static func dismissOrExpandAction(subrole: String, names: [String]) -> String? {
      if isNotification(subrole) { return closeAction(in: names) }
      if isStack(subrole), names.contains("AXPress") { return "AXPress" }
      return nil
    }
  }
}
