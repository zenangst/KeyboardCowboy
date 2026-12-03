import AccessibilitySystem
import AppKit

public extension SystemCommand {
  /// Dismisses one notification or expands a collapsed stack without clearing it.
  @MainActor
  static func dismissNotification() async throws -> Bool {
    try Task.checkCancellation()
    let applications = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui")
      .filter { !$0.isTerminated }
    guard applications.count == 1, let app = applications.first else { return false }

    return try await AccessibilitySystem.Client().withApplication(processIdentifier: app.processIdentifier) { session in
      try Operation.DismissNotification.perform(in: session)
    }
  }
}

extension Operation {
  enum DismissNotification {
    static func perform(in session: AccessibilitySystem.Session) throws -> Bool {
      for window in try session.windows() {
        var action: String?
        let target = try session.firstElement(
          under: window, includingRoot: true, missingChildren: .skipNoValueOrUnsupported,
        ) { element in
          guard let subrole = try? session.read(.subrole, of: element),
                isNotification(subrole) || isStack(subrole) else { return .descend }

          let names: [String]
          do {
            names = try session.actionNames(on: element)
          } catch let error as AccessibilitySystem.Failure
            where [.actionUnsupported, .attributeUnsupported, .noValue].contains(error.kind) {
            return .descend
          }
          action = dismissOrExpandAction(subrole: subrole, names: names)
          return action == nil ? .descend : .match
        }
        guard let target, let action else { continue }

        try session.perform(.advertised(action), on: target)
        return true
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
