import Carbon
import Commands
import Configuration
import KeyCodeSystem
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum LegacyShortcutSummary: Equatable {
  case chords([[String]])
  case unavailable

  var text: String? {
    guard case let .chords(chords) = self else { return nil }

    return chords.map { $0.joined(separator: " + ") }.joined(separator: ", then ")
  }

  private typealias Key = Command.KeyboardSequence.LayoutPlayback.Key

  init?(workflow: ConfigurationDocument.Workflow) {
    if let binding = workflow.keyboardBinding {
      guard (1 ... 16).contains(binding.shortcuts.count) else {
        self = .unavailable
        return
      }

      let labels = binding.shortcuts.compactMap {
        Self.chordLabel(key: $0.key, tokens: $0.modifiers?.map(\.rawValue) ?? [])
      }
      self = labels.count == binding.shortcuts.count ? .chords(labels) : .unavailable
      return
    }
    let trigger = Self.json(workflow.trigger) as? [String: Any]
    let payload = trigger?["keyboardShortcuts"] ?? Self.json(workflow.keyboardShortcuts)
    guard !(payload is NSNull), payload != nil || workflow.keyboardShortcuts != nil else { return nil }

    let entries = (payload as? [String: Any])?["shortcuts"] ?? payload
    // shortcut: Unusually large bindings are hidden; raise the display limits if valid v3 exports need them.
    guard let chords = entries as? [[String: Any]], (1 ... 16).contains(chords.count) else {
      self = .unavailable
      return
    }

    let labels = chords.compactMap(Self.chordLabel)
    self = labels.count == chords.count ? .chords(labels) : .unavailable
  }

  private static func json(_ legacy: LegacyJSON?) -> Any? {
    guard let bytes = legacy?.source.utf8.prefix(4097), bytes.count <= 4096 else { return nil }

    return try? JSONSerialization.jsonObject(with: Data(bytes), options: .fragmentsAllowed)
  }

  private static func chordLabel(_ chord: [String: Any]) -> [String]? {
    let rawModifiers = chord["modifiers"]
    let tokens = rawModifiers == nil || rawModifiers is NSNull ? [] : rawModifiers as? [String]
    guard let key = chord["key"] as? String, let tokens else { return nil }

    return chordLabel(key: key, tokens: tokens)
  }

  private static func chordLabel(key: String, tokens: [String]) -> [String]? {
    guard tokens.count <= 10, key.utf8.count <= 32,
          key == " " || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          key.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    else { return nil }

    let modifiers = tokens.compactMap(Key.Modifier.init(rawValue:))
    guard modifiers.count == tokens.count, Set(modifiers).count == modifiers.count else { return nil }

    let keyName: String = switch key {
    case "any": "Any Key"
    case " ", "Space", "SPACE": "Space"
    case "⏎": "Return"
    case "⌤": "Keypad Enter"
    default:
      Key(label: key).expectedKeyCode.map { EditorShortcutBadge.keyName($0, layout: nil) } ?? key
    }
    return modifiers.map(Self.modifierName) + [keyName]
  }

  private static func modifierName(_ modifier: Key.Modifier) -> String {
    switch modifier {
    case .command: "Left Command"
    case .control: "Left Control"
    case .option: "Left Option"
    case .shift: "Left Shift"
    case .rightCommand: "Right Command"
    case .rightControl: "Right Control"
    case .rightOption: "Right Option"
    case .rightShift: "Right Shift"
    case .function: "Fn"
    case .capsLock: "Caps Lock"
    }
  }
}

extension ConfigurationFile.ImportedKeyboardRoute {
  var scopeDescription: String {
    if let excludedBundleIdentifiers, !excludedBundleIdentifiers.isEmpty {
      return "all applications except " + excludedBundleIdentifiers.joined(separator: ", ")
    }
    return allowedBundles.isEmpty ? "all applications" : allowedBundles.joined(separator: ", ")
  }
}
