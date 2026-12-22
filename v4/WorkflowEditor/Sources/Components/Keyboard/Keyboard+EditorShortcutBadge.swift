import Carbon
import Configuration
import KeyCodeSystem
import SwiftUI

@Injectable
struct EditorShortcutBadge: View {
  typealias Activation = ConfigurationDocument.Workflow.KeyboardActivation
  typealias Modifier = Activation.Modifier

  static let modifiers: [Modifier] = [.control, .option, .shift, .command, .function]
  static let inputSourceChanged = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)

  let activation: Activation
  let layout: KeyCodeSystem.Layout?

  var content: some View {
    let modifiers = Self.modifiers.filter { activation.modifiers.contains($0) }
    let key = Self.keyLegend(activation.keyCode, layout: layout) ?? "Key \(activation.keyCode)"
    let spoken = modifiers.map(\.rawValue.capitalized) + [Self.keyName(activation.keyCode, layout: layout)]

    HStack(spacing: \.labelGap) {
      ForEach(modifiers, id: \.self) { modifier in
        EditorKeycap(legend: Self.symbol(modifier))
      }
      EditorKeycap(legend: key)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spoken.joined(separator: " + "))
  }

  static func conflictLabel(_ workflow: ConfigurationDocument.Workflow, layout: KeyCodeSystem.Layout?) -> String {
    func label(_ code: UInt16, _ flags: [Modifier]) -> String {
      let prefix = modifiers.filter(flags.contains).map { symbol($0) }.joined()
      return prefix + (keyLegend(code, layout: layout) ?? keyName(code, layout: layout))
    }
    if let route = workflow.importedKeyboardRoute { return route.keys.map(\.display).joined(separator: " → ") }
    if let chord = workflow.keyboardActivation ?? workflow.keyboardModeActivation {
      return label(chord.keyCode, chord.modifiers)
    }
    if let sequence = workflow.keyboardSequenceActivation {
      return sequence.chords.map { label($0.keyCode, $0.modifiers) }.joined(separator: " → ")
    }
    return LegacyShortcutSummary(workflow: workflow)?.text ?? "Keyboard shortcut"
  }

  static func keyLegend(_ code: UInt16, layout: KeyCodeSystem.Layout?) -> String? {
    (layout?.displayValue(for: Int(code)) ?? KeyCodeSystem.specialKeys[Int(code)])?.uppercased()
  }

  static func keyName(_ code: UInt16, layout: KeyCodeSystem.Layout?) -> String {
    if let name = navigationNames[Int(code)] { return name }
    return if let legend = keyLegend(code, layout: layout) {
      legend.hasPrefix("#") && legend.count > 1
        ? "Keypad \(legend.dropFirst())" : ModifierKeyboardDiagram.accessibleName(for: code, layout: layout)
    } else {
      "Key code \(code)"
    }
  }

  private static let navigationNames = [
    kVK_LeftArrow: "Left Arrow",
    kVK_RightArrow: "Right Arrow",
    kVK_UpArrow: "Up Arrow",
    kVK_DownArrow: "Down Arrow",
    kVK_ForwardDelete: "Forward Delete",
    kVK_PageUp: "Page Up",
    kVK_PageDown: "Page Down",
    kVK_Home: "Home",
    kVK_End: "End",
    kVK_ANSI_KeypadEnter: "Keypad Enter",
    kVK_Help: "Help",
  ]

  static func symbol(_ modifier: Modifier) -> String {
    switch modifier {
    case .control: "⌃"
    case .option: "⌥"
    case .shift: "⇧"
    case .command: "⌘"
    case .function: "fn"
    }
  }
}
