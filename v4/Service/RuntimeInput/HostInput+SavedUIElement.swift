import AppKit
import ApplicationServices
import Commands
import MouseFeature
import UIAutomationFeature

@MainActor
public extension HostInput {
  /// Executes the saved UI Element step; static text uses a PID-directed click.
  static func pressSavedUIElement(_ command: Command.UIElement, in application: NSRunningApplication?) async throws -> Bool {
    try await runSavedUIElement(command, clickStaticText: { value in
      try await UIAutomation.withVerifiedUniqueStaticText(value: value, in: application) { pid, point, verify in
        try Mouse.postClick(at: point, to: pid) {
          try verify()
          return true
        }
      }
    }, pressButton: { try await pressSavedButton($0, in: application) })
  }
}

@MainActor
extension HostInput {
  static func runSavedUIElement(
    _ command: Command.UIElement, clickStaticText: (String) async throws -> Bool,
    pressButton: (Command.UIElement) async throws -> Bool,
  ) async throws -> Bool {
    try Task.checkCancellation()
    guard command.isValid else { return false }

    if command.role == .staticText { return try await clickStaticText(command.value) }
    return try await pressButton(command)
  }

  private static func pressSavedButton(_ command: Command.UIElement, in application: NSRunningApplication?) async throws -> Bool {
    let role: String? = switch command.role {
    case .button: kAXButtonRole
    case .radioButton: kAXRadioButtonRole
    case .popUpButton: kAXPopUpButtonRole
    case .menuButton: kAXMenuButtonRole
    case .staticText: nil
    }
    let property: UIAutomation.Property? = switch command.property {
    case .title: .title
    case .identifier: .identifier
    case .description: .description
    case .value: nil
    }
    guard let role, let property else { return false }

    return try await UIAutomation.pressUniqueButton(role: .init(rawValue: role), property: property, value: command.value, in: application)
  }
}
