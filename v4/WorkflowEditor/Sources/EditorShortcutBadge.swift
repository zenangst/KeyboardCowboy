import Carbon
import Configuration
import KeyCodeSystem
import SwiftUI

struct EditorShortcutBadge: View {
  typealias Activation = ConfigurationDocument.Workflow.KeyboardActivation
  typealias Modifier = Activation.Modifier

  static let modifiers: [Modifier] = [.control, .option, .shift, .command, .function]
  static let inputSourceChanged = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)

  let activation: Activation
  let layout: KeyCodeSystem.Layout?

  var body: some View {
    let modifiers = Self.modifiers.filter { activation.modifiers.contains($0) }
    let key = Self.keyLegend(activation.keyCode, layout: layout) ?? "Key \(activation.keyCode)"
    let spoken = modifiers.map(\.rawValue.capitalized) + [Self.keyName(activation.keyCode, layout: layout)]

    Text(modifiers.map(Self.symbol).joined() + key)
      .font(.caption.monospaced())
      .padding(.horizontal, 6)
      .padding(.vertical, 3)
      .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
      .accessibilityLabel(spoken.joined(separator: " + "))
  }

  static func keyLegend(_ code: UInt16, layout: KeyCodeSystem.Layout?) -> String? {
    (layout?.displayValue(for: Int(code)) ?? KeyCodeSystem.specialKeys[Int(code)])?.uppercased()
  }

  static func keyName(_ code: UInt16, layout: KeyCodeSystem.Layout?) -> String {
    switch Int(code) {
    case kVK_LeftArrow: "Left Arrow"
    case kVK_RightArrow: "Right Arrow"
    case kVK_UpArrow: "Up Arrow"
    case kVK_DownArrow: "Down Arrow"
    case kVK_ForwardDelete: "Forward Delete"
    case kVK_PageUp: "Page Up"
    case kVK_PageDown: "Page Down"
    case kVK_Home: "Home"
    case kVK_End: "End"
    case kVK_ANSI_KeypadEnter: "Keypad Enter"
    case kVK_Help: "Help"
    default:
      if let legend = keyLegend(code, layout: layout) {
        legend.hasPrefix("#") && legend.count > 1
          ? "Keypad \(legend.dropFirst())" : ModifierKeyboardDiagram.accessibleName(for: code, layout: layout)
      } else {
        "Key code \(code)"
      }
    }
  }

  private static func symbol(_ modifier: Modifier) -> String {
    switch modifier {
    case .control: "⌃"
    case .option: "⌥"
    case .shift: "⇧"
    case .command: "⌘"
    case .function: "fn "
    }
  }
}
