import Commands
import Configuration
import KeyCodeSystem
import SwiftUI
import UniformTypeIdentifiers

@Injectable
struct WorkflowIconStack: View {
  let commands: [ConfigurationDocument.CommandRow]

  var content: some View {
    let layers = commands.prefix(3)
    ZStack(alignment: .top) {
      if commands.isEmpty {
        Image(systemName: "app.dashed").foregroundStyle(.secondary)
      }
      // Layer positions stay distinct even for imported commands with conflicting IDs.
      ForEach(Array(layers.enumerated()), id: \.offset) { depth, command in
        let size = CGFloat(24 - depth * 4)
        CommandIcon(command: command)
          .frame(width: size, height: size)
          .shadow(color: .black.opacity(0.3), radius: 1, y: -1)
          .padding(.top, CGFloat(layers.count - 1 - depth) * 4)
          .zIndex(-Double(depth))
      }
    }
    .frame(width: 24, height: 32)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

@Injectable
struct CommandIcon: View {
  let command: ConfigurationDocument.CommandRow

  var content: some View {
    image
      .resizable()
      .scaledToFit()
      .overlay {
        if case let .keyboardSequence(sequence) = command.content {
          Text(keyLegend(sequence))
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(2)
        }
      }
      .opacity(command.isEffectivelyEnabled ? 1 : 0.5)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private var image: Image {
    switch command.content {
    case let .application(app):
      if app.action == .peek { artwork("AppPeek") } else { application(app.application.bundleIdentifier) }
    case let .open(open):
      if let app = open.application {
        application(app.bundleIdentifier)
      } else {
        Image(nsImage: NSWorkspace.shared.icon(for: fileType(open.path)))
      }
    case .shortcut: application("com.apple.shortcuts")
    case let .script(script):
      if case .path = script.source { application("com.apple.ScriptEditor2") } else { artwork("Script") }
    case .runWorkflow: Image(systemName: "square.stack.3d.up.fill")
    case .unsupported: artwork(legacyArtwork)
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
    case .appFocus: artwork("AppFocus")
    case .workspace: artwork("Workspace")
    case .assignWorkspace, .moveWorkspace: artwork("DynamicWorkspace")
    case .previousWorkspace: artwork("PreviousWorkspace")
    case .text: artwork("Typing")
    case .mouse: artwork("Mouse")
    case .menuBar: artwork("Menu")
    case .uiElement: artwork("UIElement")
    case .activateLastApplication: artwork("ActivateLastApplication")
    case .legacyUserMode: artwork("UserMode")
    case .repeatLastWorkflow: artwork("RepeatLastWorkflow")
    }
  }

  private func artwork(_ name: String) -> Image {
    guard let icon = Bundle.module.image(forResource: name) else { return Image(systemName: "questionmark.app") }

    return Image(nsImage: icon)
  }

  private func application(_ identifier: String) -> Image {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
      return artwork("GenericApp")
    }

    return Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
  }

  private func fileType(_ path: String) -> UTType {
    if let scheme = URL(string: path)?.scheme, scheme != "file" { return .url }
    if path.hasSuffix("/") { return .folder }
    return UTType(filenameExtension: (path as NSString).pathExtension) ?? .data
  }

  private func keyLegend(_ sequence: Command.KeyboardSequence) -> String {
    if let label = sequence.layoutPlayback?.keys.first?.label { return label }
    guard let key = sequence.keys.first else { return "⌨" }

    return EditorShortcutBadge.keyLegend(key.keyCode, layout: try? KeyCodeSystem.Layout.current()) ?? "⌨"
  }

  private var legacyArtwork: String {
    typealias Fields = [String: Any]
    guard let source = command.legacyPayload?.source,
          let envelope = try? JSONSerialization.jsonObject(with: Data(source.utf8)) as? Fields else { return "Warning" }

    if let system = envelope["systemCommand"] as? Fields, system["kind"] as? String == "hideAllApps" {
      return "HideAll"
    }
    guard let builtin = envelope["builtInCommand"] as? Fields, let kind = builtin["kind"] as? Fields
    else { return "Warning" }

    if kind["windowSwitcher"] != nil { return "WindowSwitcher" }
    if kind["commandLine"] != nil { return "CommandLine" }
    if kind["userMode"] != nil { return "UserMode" }
    if let macro = kind["macro"] as? Fields, let action = macro["action"] as? Fields,
       let type = action["kind"] as? Fields {
      if type["record"] != nil { return "MacroRecord" }
      if type["remove"] != nil { return "MacroRemove" }
    }
    return "Warning"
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
