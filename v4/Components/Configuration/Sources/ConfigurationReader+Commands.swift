import Commands
import CoreFoundation
import Foundation
import Migration

extension ConfigurationReader {
  private typealias Content = ConfigurationDocument.CommandRow.Content
  private typealias Fields = [String: Any]
  private static func decode<T: Decodable>(_ input: Any, as type: T.Type = T.self) throws -> T {
    let data = try JSONSerialization.data(withJSONObject: input, options: [.fragmentsAllowed])
    return try JSONDecoder().decode(type, from: data)
  }

  static func parseCommandContent(kind: String, payload: Any) -> ConfigurationDocument.CommandRow.Content {
    let fields = payload as? [String: Any] ?? [:]
    if let meta = fields["meta"] as? [String: Any],
       let option = meta["notification"], !(option is NSNull),
       (try? decode(option, as: Command.Notification.self)) == nil { return .unsupported }

    do {
      switch kind {
      case "textCommand": return try V3TextCommand.convert(fields).map(Content.text) ?? .unsupported
      case "keyboardCommand":
        switch try V3KeyboardCommand.convert(fields) {
        case let .keyboardSequence(sequence): return .keyboardSequence(sequence)
        case let .inputSource(source): return .inputSource(source)
        case .unsupported: return .unsupported
        }
      default: return try command(kind, fields: fields, payload: payload)
      }
    } catch {
      return .invalid("Invalid \(kind) payload: \(error)")
    }
  }

  private static func command(_ kind: String, fields: Fields, payload: Any) throws -> Content {
    switch kind {
    case "runShortcut": return try V3ShortcutCommand.convert(fields).map(Content.shortcut) ?? .unsupported
    case "scriptCommand":
      let command: Command.Script = try decode(payload)
      return command.isSupportedInlineAppleScript || command
        .isSupportedAppleScriptFile ? .script(command) : .unsupported
    case "mouseCommand": return try V3MouseCommand.convert(fields).map(Content.mouse) ?? .unsupported
    case "menuBarCommand": return try V3MenuBarCommand.convert(fields).map(Content.menuBar) ?? .unsupported
    case "uiElementCommand":
      return try V3UIElementCommand.convert(fields).map(Content.uiElement) ?? .unsupported
    case "openCommand": return try V3OpenCommand.convert(fields).map(Content.open) ?? .unsupported
    case "applicationCommand" where fields["action"] as? String == "peek":
      guard let command = try? V3ApplicationCommand.convert(fields),
            ConfigurationFile.isKeyboardPeekTarget(command.application.bundleIdentifier),
            command.modifiers.isSubset(of: ConfigurationFile.keyboardPeekModifiers) else { return .unsupported }

      return .application(command)
    case "applicationCommand":
      return try V3ApplicationCommand.convert(fields).map(Content.application) ?? .unsupported
    default: return try windowCommand(kind, fields: fields)
    }
  }

  private static func windowCommand(_ kind: String, fields: Fields) throws -> Content {
    switch kind {
    case "windowFocusCommand": return try V3WindowCommand.focus(fields).map(Content.windowFocus) ?? .unsupported
    case "windowTilingCommand": return try V3WindowCommand.tiling(fields).map(Content.windowTiling) ?? .unsupported
    case "windowManagementCommand":
      return try V3WindowCommand.management(fields).map(Content.windowManagement) ?? .unsupported
    case "systemCommand": return try systemCommand(fields)
    case "builtInCommand":
      return try V3RepeatLastCommand.convert(fields).map(Content.repeatLastWorkflow) ?? .unsupported
    case "bundledCommand":
      return try V3WindowTidy.convert(fields).map(Content.windowTidy) ?? .unsupported
    default: return .unsupported
    }
  }

  private static func systemCommand(_ fields: Fields) throws -> Content {
    guard let command = try V3SystemCommand.convert(fields) else { return .unsupported }

    if let action = ConfigurationDocument.CommandRow.DockAction(rawValue: command.kind) {
      return .dock(action, metadata: command.meta)
    }
    if let kind = Command.WindowSystem.Kind(rawValue: command.kind) {
      return .windowSystem(.init(kind: kind, meta: command.meta))
    }
    switch command.kind {
    case "activateLastApplication": return .activateLastApplication(command.meta)
    case "showNotificationCenter": return .showNotificationCenter(command.meta)
    case "dismissNotification": return .dismissNotification(command.meta)
    default: return .unsupported
    }
  }
}
