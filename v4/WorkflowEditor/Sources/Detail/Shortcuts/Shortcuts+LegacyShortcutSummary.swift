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

  typealias Key = Command.KeyboardSequence.LayoutPlayback.Key

  init?(workflow: ConfigurationDocument.Workflow) {
    do {
      guard let chords = try workflow.shortcutSummary() else { return nil }
      guard (1 ... 16).contains(chords.count) else {
        self = .unavailable
        return
      }

      let labels = chords.compactMap {
        Self.chordLabel(key: $0.key, tokens: $0.modifiers.map(\.rawValue))
      }
      self = labels.count == chords.count ? .chords(labels) : .unavailable
    } catch {
      self = .unavailable
    }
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
    case let letter where letter.utf8.count == 1 && letter.first?.isLetter == true: letter.uppercased()
    default:
      Key(label: key).expectedKeyCode.map { EditorShortcutBadge.keyName($0, layout: nil) } ?? key
    }
    return modifiers.map(Self.modifierName) + [keyName]
  }

  static func modifierName(_ modifier: Key.Modifier) -> String {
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
