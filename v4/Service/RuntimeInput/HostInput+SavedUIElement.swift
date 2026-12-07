import AppKit
import Commands
import UIAutomationFeature

@MainActor
public extension HostInput {
  static func pressSavedUIElement(_ command: Command.UIElement, in application: NSRunningApplication?) async throws -> Bool {
    let property: UIAutomation.Property = switch command.property {
    case .title: .title
    case .identifier: .identifier
    }
    return try await UIAutomation.pressUniqueButton(property: property, value: command.value, in: application)
  }
}
