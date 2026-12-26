import Configuration
import Foundation

enum EditorCommandKindLabel {
  private static let labels = [
    "applicationCommand": "Application",
    "activateLastApplication": "Activate Last Application",
    "appFocus": "App Focus",
    "assignWorkspace": "Assign Workspace",
    "buttonPredicate": "UI Element Predicate",
    "builtInCommand": "Built-in Command",
    "bundledCommand": "Window Tidy",
    "dismissNotification": "Dismiss Notification",
    "inputSourceCommand": "Input Source",
    "keyboardCommand": "Keyboard Shortcut",
    "keyboardPanel": "Keyboard Panel",
    "keyboardSequence": "Keyboard Sequence",
    "legacyUserMode": "User Mode",
    "menuBarCommand": "Menu Bar",
    "mouseCommand": "Mouse",
    "openCommand": "Open",
    "openNotification": "Open Notification",
    "openNotificationDetails": "Open Notification Details",
    "outputJXA": "Script Output",
    "previousWorkspace": "Previous Workspace",
    "repeatLastWorkflow": "Repeat Last Workflow",
    "runShortcut": "Run Shortcut",
    "runWorkflow": "Run Workflow",
    "selectionProducer": "Script Output",
    "scriptCommand": "Shell Script",
    "showNotificationCenter": "Show Notification Center",
    "systemCommand": "System Command",
    "textCommand": "Insert Text",
    "unresolvedCommandLine": "Interactive Command Line",
    "uiElementCommand": "UI Element",
    "userMode": "User Mode",
    "workspace": "Workspace",
    "moveWorkspace": "Move Workspace",
    "windowFocusCommand": "Window Focus",
    "windowManagementCommand": "Window Management",
    "windowTilingCommand": "Window Tiling",
  ]

  static func displayName(for name: String) -> String {
    labels[name] ?? name
  }

  static func displayPath(for name: String) -> String {
    let components = name.components(separatedBy: " › ")
    guard let last = components.last, last != name else { return displayName(for: name) }

    let display = displayName(for: last)
    guard display != last else { return name }

    return (components.dropLast() + [display]).joined(separator: " › ")
  }

  static func label(for kind: String?) -> String {
    labels[kind ?? ""] ?? "Unsupported Command"
  }

  static func unsupportedDescription(for kind: String?) -> String {
    let label = label(for: kind)
    return label == "Unsupported Command" ? label : "Unsupported \(label)"
  }

  static func label(for kind: ConfigurationFile.MacroSlotPreview.Claim.Kind) -> String {
    switch kind {
    case .shortcut: "Shortcut"
    case .prefix: "Shortcut Prefix"
    case .continuation: "Shortcut Continuation"
    case .workspace: "Workspace"
    case .wildcard: "Wildcard Shortcut"
    }
  }
}

extension ConfigurationDocument.CommandRow {
  var editorDisplayName: String {
    guard let fallback = editorFallbackLabel(for: name) else { return name }

    if let metadataName, editorFallbackLabel(for: metadataName) == nil { return metadataName }
    return fallback
  }

  private func editorFallbackLabel(for name: String) -> String? {
    let isGeneric = name == kind || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    switch content {
    case let .application(command) where isGeneric || name == command.action.rawValue:
      return "\(command.action.displayValue) App"
    case let .dock(action, _) where isGeneric || name == action.rawValue:
      return ConfigurationFile.SystemCommand.dock(action).name
    case .showNotificationCenter where isGeneric || name == "showNotificationCenter":
      return "Show Notification Center"
    case let .navigation(action, _) where isGeneric || Self.navigationFallbackNames.contains(name):
      return ConfigurationFile.SystemCommand.navigation(action).name
    case let .windowFocus(command) where isGeneric || name == command.kind.rawValue:
      return String(localized: command.kind.focusLabel)
    case let .windowTiling(command) where isGeneric || name == command.kind.rawValue:
      return String(localized: command.kind.tilingLabel)
    case let .windowSystem(command) where isGeneric || name == command.kind.rawValue:
      return String(localized: command.kind.actionLabel)
    case let .script(command) where isGeneric:
      return String(localized: command.kind.editorLabel)
    default:
      return isGeneric ? EditorCommandKindLabel.label(for: kind) : nil
    }
  }

  private static let navigationFallbackNames: Set<String> = [
    "openAppInSpace", "desktop", "moveWindowToDesktop", "nextSpace", "previousSpace", "backSpace", "lastFocusedWindow",
  ]
}
