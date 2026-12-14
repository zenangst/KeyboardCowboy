import AppKit
import ApplicationServices
import Commands
import MouseFeature
import UIAutomationFeature

@MainActor
public extension HostInput {
  /// Executes the saved UI Element step; static text uses a PID-directed click.
  static func pressSavedUIElement(_ command: Command.UIElement, in application: NSRunningApplication?, expectedWindowID: CGWindowID? = nil) async throws -> Bool {
    try await runSavedUIElement(command, clickStaticText: { value in
      try await UIAutomation.withVerifiedUniqueStaticText(value: value, in: application) { pid, point, verify in
        try Mouse.postClick(at: point, to: pid) {
          try verify()
          return true
        }
      }
    }, pressButton: { role, property, value in
      let property: UIAutomation.Property = switch property {
      case .title: .title
      case .identifier: .identifier
      case .description: .description
      case .value: .value
      }
      if let role {
        return try await UIAutomation.pressUniqueButton(role: .init(rawValue: role), property: property, value: value, in: application,
                                                        expectedWindowID: expectedWindowID)
      }
      return try await UIAutomation.pressUniqueButton(matchingAnyRoleBy: property, value: value, in: application, expectedWindowID: expectedWindowID)
    })
  }
}

@MainActor
extension HostInput {
  static func runSavedUIElement(
    _ command: Command.UIElement, clickStaticText: (String) async throws -> Bool,
    pressButton: (String?, Command.UIElement.Property, String) async throws -> Bool,
  ) async throws -> Bool {
    try Task.checkCancellation()
    guard command.isValid else { return false }

    let role: String?
    switch command.role {
    case .button: role = kAXButtonRole
    case .radioButton: role = kAXRadioButtonRole
    case .popUpButton: role = kAXPopUpButtonRole
    case .menuButton: role = kAXMenuButtonRole
    case .wildcard: role = nil
    case .staticText: return try await clickStaticText(command.value)
    }
    return try await pressButton(role, command.property, command.value)
  }
}
