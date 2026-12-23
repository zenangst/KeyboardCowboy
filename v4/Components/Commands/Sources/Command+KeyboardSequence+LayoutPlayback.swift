import Carbon
import Foundation

public extension Command.KeyboardSequence {
  struct LayoutPlayback: Hashable, Codable, Sendable {
    public struct Key: Hashable, Codable, Sendable {
      /// Unsuffixed modifier tokens encode the left-side device flag.
      public enum Modifier: String, Codable, Sendable {
        case command = "@", control = "^", option = "~", shift = "$"
        case rightCommand = "r@", rightControl = "r^", rightOption = "r~", rightShift = "r$"
        case function = "fn", capsLock = "⇪"
      }

      public let shortcutID: String?
      public var label: String
      private var savedModifiers: [Modifier]?
      public var modifiers: [Modifier] {
        get { savedModifiers ?? [] }
        set { savedModifiers = newValue }
      }

      public init(label: String, modifiers: [Modifier]? = [], shortcutID: String? = nil) {
        self.shortcutID = shortcutID
        self.label = label
        savedModifiers = shortcutID == nil ? modifiers ?? [] : modifiers
      }

      private enum CodingKeys: String, CodingKey { case shortcutID, label, savedModifiers = "modifiers" }

      public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        shortcutID = try fields.decodeIfPresent(String.self, forKey: .shortcutID)
        label = try fields.decode(String.self, forKey: .label)
        if shortcutID == nil || fields.contains(.savedModifiers) {
          savedModifiers = try fields.decode([Modifier].self, forKey: .savedModifiers)
        }
      }

      /// Only keys that can use native fixed playback without losing special-event flags.
      public var fixedKeyCode: UInt16? { Self.fixedKeyCodes[label].map(UInt16.init) }

      public init?(fixedKeyCode: UInt16) {
        guard let label = Self.fixedKeyCodes.first(where: { $0.value == Int(fixedKeyCode) })?.key else { return nil }

        self.init(label: label)
      }

      /// A named key must still resolve to this code in the active layout.
      public var expectedKeyCode: UInt16? {
        fixedKeyCode ?? Self.flaggedKeyCodes[label.uppercased()].map(UInt16.init)
      }

      fileprivate var isValid: Bool {
        guard Set(modifiers).count == modifiers.count else { return false }

        if expectedKeyCode != nil { return true }

        // shortcut: Only printable labels and the known fixed keys are imported; other named keys need explicit
        // support.
        return label.utf16.count <= 4 && label.count == 1
          && !["⇪", "⌘", "⌥", "⌃", "⇧", "ƒ"].contains(label)
          && label.unicodeScalars
          .allSatisfy {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
          }
      }

      private static let fixedKeyCodes = [
        "Space": kVK_Space, "⌫": kVK_Delete, "⌦": kVK_ForwardDelete, "↘": kVK_End, "↖": kVK_Home,
        "⎋": kVK_Escape, "⇟": kVK_PageDown, "⇞": kVK_PageUp, "↩": kVK_Return, "⌅": kVK_ANSI_KeypadEnter,
        "⇥": kVK_Tab, "?⃝": kVK_Help, "#0": kVK_ANSI_Keypad0, "#1": kVK_ANSI_Keypad1, "#2": kVK_ANSI_Keypad2,
        "#3": kVK_ANSI_Keypad3, "#4": kVK_ANSI_Keypad4, "#5": kVK_ANSI_Keypad5, "#6": kVK_ANSI_Keypad6,
        "#7": kVK_ANSI_Keypad7, "#8": kVK_ANSI_Keypad8, "#9": kVK_ANSI_Keypad9,
      ]

      private static let flaggedKeyCodes = [
        "←": kVK_LeftArrow, "→": kVK_RightArrow, "↑": kVK_UpArrow, "↓": kVK_DownArrow,
        "F1": kVK_F1, "F2": kVK_F2, "F3": kVK_F3, "F4": kVK_F4, "F5": kVK_F5,
        "F6": kVK_F6, "F7": kVK_F7, "F8": kVK_F8, "F9": kVK_F9, "F10": kVK_F10,
        "F11": kVK_F11, "F12": kVK_F12, "F13": kVK_F13, "F14": kVK_F14, "F15": kVK_F15,
        "F16": kVK_F16, "F17": kVK_F17, "F18": kVK_F18, "F19": kVK_F19, "F20": kVK_F20,
      ]
    }

    public let keys: [Key]
    public let iterations: Int

    public init(keys: [Key], iterations: Int) {
      self.keys = keys
      self.iterations = iterations
    }

    public var isValid: Bool {
      let ids = keys.compactMap(\.shortcutID)
      return !ids.contains("") && Set(ids).count == ids.count
        && Command.KeyboardSequence.supportedLengths.contains(keys.count)
        && iterations > 0 && iterations <= Command.KeyboardSequence.supportedLengths.upperBound / keys.count
        && keys.allSatisfy(\.isValid)
    }
  }
}
