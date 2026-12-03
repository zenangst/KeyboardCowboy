public extension SystemCommand {
  enum Action: String, Codable, CaseIterable, Sendable {
    case activateLastApplication
    case applicationWindows
    case dismissNotification
    case fillAllOpenWindows
    case hideAllApps
    case minimizeAllOpenWindows
    case missionControl
    case showDesktop
    case showNotificationCenter
  }
}
