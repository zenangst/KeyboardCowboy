import Commands
import Configuration
import KeyCodeSystem
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct CommandIconResolver {
  let command: ConfigurationDocument.CommandRow

  var image: Image {
    switch command.content {
    case let .application(app):
      if app.action == .peek { artwork("AppPeek") } else { application(app.application.bundleIdentifier) }
    case let .open(open):
      if let app = open.application {
        application(app.bundleIdentifier)
      } else {
        fileIcon(fileType(open.path))
      }
    case .shortcut: application("com.apple.shortcuts")
    case .selectionProducer, .outputJXA: artwork("Script")
    case let .script(script):
      if case .path = script.source { application("com.apple.ScriptEditor2") } else { artwork("Script") }
    case .runWorkflow:
      if let symbol = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: nil) {
        CommandIconArtwork.shared.image(for: "symbol:runWorkflow") { symbol }.renderingMode(.template)
      } else {
        artwork("GenericApp")
      }
    case .unsupported: artwork(unsupportedArtwork)
    case .invalid: artwork("Error")
    case let .windowFocus(focus): artwork(focus.kind.artworkName)
    case let .windowTiling(tile): artwork("Tile-\(tile.kind.rawValue)")
    case .windowManagement: artwork("WindowManagement")
    case .windowTidy: artwork("WindowTidy")
    case let .windowSystem(system): artwork(system.kind == .minimizeAllOpenWindows ? "MinimizeAll" : "Tile-fill")
    case let .dock(action, _): artwork(action == .showDesktop ? "Dock" : "MissionControl")
    case .showNotificationCenter, .dismissNotification, .openNotification, .openNotificationDetails: artwork("Dock")
    case .navigation(.lastFocusedWindow, _): artwork("WindowSwitcher")
    case .navigation: artwork("MissionControl")
    case .inputSource: artwork("InputSource")
    case .keyboardSequence: artwork("Keyboard")
    case let .keyboardPanel(action, _, _):
      switch action {
      case .recordMacro: artwork("MacroRecord")
      case .removeMacro: artwork("MacroRemove")
      case .windowSwitcher: artwork("WindowSwitcher")
      }
    case .appFocus: artwork("AppFocus")
    case .workspace: artwork("Workspace")
    case .assignWorkspace, .moveWorkspace: artwork("DynamicWorkspace")
    case .previousWorkspace: artwork("PreviousWorkspace")
    case .text: artwork("Typing")
    case .mouse: artwork("Mouse")
    case .menuBar: artwork("Menu")
    case .uiElement, .buttonPredicate: artwork("UIElement")
    case .activateLastApplication: artwork("ActivateLastApplication")
    case .legacyUserMode, .userMode, .unresolvedUserMode: artwork("UserMode")
    case .unresolvedCommandLine: artwork("CommandLine")
    case .repeatLastWorkflow: artwork("RepeatLastWorkflow")
    }
  }

  private func artwork(_ name: String) -> Image {
    guard let icon = Bundle.module.image(forResource: name) else { return Image(systemName: "questionmark.app") }

    return Image(nsImage: icon)
  }

  static func applicationIcon(forBundleIdentifier identifier: String) -> Image? {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
      return nil
    }

    return CommandIconArtwork.shared.image(for: "app:\(url.path)") { NSWorkspace.shared.icon(forFile: url.path) }
  }

  static func groupApplicationIcon(for rule: ConfigurationFile.GroupApplicationRule?) -> Image? {
    guard case let .allow(bundleIdentifiers)? = rule else { return nil }

    return bundleIdentifiers.lazy.compactMap(applicationIcon(forBundleIdentifier:)).first
  }

  private func application(_ identifier: String) -> Image {
    Self.applicationIcon(forBundleIdentifier: identifier) ?? artwork("GenericApp")
  }

  private func fileIcon(_ type: UTType) -> Image {
    CommandIconArtwork.shared.image(for: "file:\(type.identifier)") { NSWorkspace.shared.icon(for: type) }
  }

  private func fileType(_ path: String) -> UTType {
    if let scheme = URL(string: path)?.scheme, scheme != "file" { return .url }
    if path.hasSuffix("/") { return .folder }
    return UTType(filenameExtension: (path as NSString).pathExtension) ?? .data
  }

  var keyLegend: String? {
    guard case let .keyboardSequence(sequence) = command.content else { return nil }

    if let label = sequence.layoutPlayback?.keys.first?.label { return label }
    guard let key = sequence.keys.first else { return "⌨" }

    return EditorShortcutBadge.keyLegend(key.keyCode, layout: try? KeyCodeSystem.Layout.current()) ?? "⌨"
  }

  var unsupportedArtwork: String {
    switch command.unsupportedCommandHint {
    case .hideAllApps: "HideAll"
    case .windowSwitcher: "WindowSwitcher"
    case .commandLine: "CommandLine"
    case .userMode: "UserMode"
    case .recordMacro: "MacroRecord"
    case .removeMacro: "MacroRemove"
    case nil: "Warning"
    }
  }
}

private extension Command.WindowFocus.Kind {
  var artworkName: String {
    switch self {
    case .moveFocusToNextWindowOnLeft: "Focus-left"
    case .moveFocusToNextWindowOnRight: "Focus-right"
    case .moveFocusToNextWindowUpwards: "Focus-up"
    case .moveFocusToNextWindowDownwards: "Focus-down"
    case .moveFocusToNextWindowUpperLeftQuarter: "Focus-upperLeft"
    case .moveFocusToNextWindowUpperRightQuarter: "Focus-upperRight"
    case .moveFocusToNextWindowLowerLeftQuarter: "Focus-lowerLeft"
    case .moveFocusToNextWindowLowerRightQuarter: "Focus-lowerRight"
    case .moveFocusToNextWindowCenter: "Focus-center"
    case .moveFocusToNextWindowFront: "Focus-next-activeApplication"
    case .moveFocusToPreviousWindowFront: "Focus-previous-activeApplication"
    case .moveFocusToNextWindow, .moveFocusToNextWindowInStack: "Focus-next-visibleWindows"
    case .moveFocusToPreviousWindow, .moveFocusToPreviousWindowInStack: "Focus-previous-visibleWindows"
    case .moveFocusToNextWindowGlobal: "Focus-next-allWindows"
    case .moveFocusToPreviousWindowGlobal: "Focus-previous-allWindows"
    }
  }
}
