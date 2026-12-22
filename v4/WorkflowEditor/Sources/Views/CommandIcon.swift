import Bonzai
import Commands
import Configuration
import KeyCodeSystem
import SwiftUI
import UniformTypeIdentifiers

@Injectable
struct WorkflowIconStack: View {
  @Brand private var brand
  let commands: [ConfigurationDocument.CommandRow]

  var content: some View {
    let layers = commands.prefix(3)
    let side = brand.commandIconSize
    let step = brand.spacing.small
    ZStack(alignment: .top) {
      if commands.isEmpty {
        Image(systemName: "app.dashed").foregroundStyle(.secondary)
      }
      // Layer positions stay distinct even for imported commands with conflicting IDs.
      ForEach(Array(layers.enumerated()), id: \.offset) { depth, command in
        let size = side - CGFloat(depth) * step
        CommandIcon(command: command)
          .frame(width: size, height: size)
          .background(Color(.windowBackgroundColor))
          .clipShape(RoundedRectangle(cornerRadius: brand.cornerRadius.small * size / side))
          .shadow(color: .black.opacity(0.3), radius: 2, y: -1)
          .padding(.top, CGFloat(layers.count - 1 - depth) * step)
          .zIndex(-Double(depth))
      }
    }
    .frame(width: side, height: side + 2 * step)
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
          GeometryReader { proxy in
            Text(keyLegend(sequence))
              .font(.system(size: proxy.size.height * 0.46, weight: .semibold, design: .rounded))
              .foregroundStyle(.white)
              .lineLimit(1)
              .minimumScaleFactor(0.5)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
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
        fittedIcon(NSWorkspace.shared.icon(for: fileType(open.path)))
      }
    case .shortcut: application("com.apple.shortcuts")
    case let .script(script):
      if case .path = script.source { application("com.apple.ScriptEditor2") } else { artwork("Script") }
    case .runWorkflow:
      if let symbol = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: nil) {
        fittedIcon(symbol).renderingMode(.template)
      } else {
        artwork("GenericApp")
      }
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

    return fittedIcon(NSWorkspace.shared.icon(forFile: url.path))
  }

  // Workspace icons include transparent margins that vary by app and file type.
  private func fittedIcon(_ icon: NSImage) -> Image {
    let samples = 64
    let canvas = CGRect(x: 0, y: 0, width: samples, height: samples)
    var rect = canvas
    guard let source = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
          let mask = CGContext(
            data: nil, width: samples, height: samples, bitsPerComponent: 8, bytesPerRow: samples,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue,
          ), let data = mask.data else { return Image(nsImage: icon) }

    mask.draw(source, in: canvas)
    let alpha = data.assumingMemoryBound(to: UInt8.self)
    var bounds = CGRect.null
    // Ignore faint drop shadows when measuring the artwork.
    let threshold = UInt8(0.3 * Double(UInt8.max))
    for index in 0 ..< (samples * samples) where alpha[index] > threshold {
      bounds = bounds.union(CGRect(x: index % samples, y: index / samples, width: 1, height: 1))
    }
    let scale = CGAffineTransform(
      scaleX: CGFloat(source.width) / canvas.width,
      y: CGFloat(source.height) / canvas.height,
    )
    guard !bounds.isNull, let cropped = source.cropping(to: bounds.applying(scale)) else { return Image(nsImage: icon) }

    return Image(decorative: cropped, scale: 1)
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
