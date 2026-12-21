import Carbon

public extension KeyCodeSystem {
  /// A compact keyboard diagram. Hardware family describes geometry, not the selected input language.
  enum KeyboardGeometry: String, CaseIterable, Sendable {
    case ansi = "ANSI", iso = "ISO", jis = "JIS"

    public static let width: Double = 15
    public static let height: Double = 6

    @MainActor public static func current() -> Self? {
      switch KBGetLayoutType(Int16(LMGetKbdType())) {
      case UInt32(kKeyboardANSI): .ansi
      case UInt32(kKeyboardISO): .iso
      case UInt32(kKeyboardJIS): .jis
      default: nil
      }
    }

    public struct Key: Identifiable, Sendable {
      public let id: UInt16
      public let x: Double
      public let y: Double
      public let width: Double
      public let height: Double
      /// The inset of the lower half of a two-row Return key.
      public let lowerInset: Double

      fileprivate init(
        _ code: Int,
        x: Double,
        y: Double,
        width: Double = 1,
        height: Double = 1,
        lowerInset: Double = 0,
      ) {
        id = UInt16(code)
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.lowerInset = lowerInset
      }
    }

    public var keys: [Key] {
      var keys: [Key] = []
      func row(_ y: Double, _ keysInRow: [(Int, Double)]) {
        var x = 0.0
        for (code, width) in keysInRow {
          keys.append(.init(code, x: x, y: y, width: width))
          x += width
        }
      }
      func unit(_ codes: [Int]) -> [(Int, Double)] { codes.map { ($0, 1) } }

      row(0, [(kVK_Escape, 1.5)] + [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
      ].map { ($0, 1.125) })
      let digits = [
        kVK_ANSI_1,
        kVK_ANSI_2,
        kVK_ANSI_3,
        kVK_ANSI_4,
        kVK_ANSI_5,
        kVK_ANSI_6,
        kVK_ANSI_7,
        kVK_ANSI_8,
        kVK_ANSI_9,
        kVK_ANSI_0,
        kVK_ANSI_Minus,
        kVK_ANSI_Equal,
      ]
      row(1, unit(self == .jis ? digits + [kVK_JIS_Yen] : [kVK_ANSI_Grave] + digits) + [(kVK_Delete, 2)])

      let top = [(kVK_Tab, 1.5)] + unit([
        kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_E, kVK_ANSI_R, kVK_ANSI_T, kVK_ANSI_Y, kVK_ANSI_U, kVK_ANSI_I,
        kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket,
      ])
      let home = [(kVK_CapsLock, 1.75)] + unit([
        kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_D, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_J, kVK_ANSI_K,
        kVK_ANSI_L, kVK_ANSI_Semicolon, kVK_ANSI_Quote,
      ])
      if self == .ansi {
        row(2, top + [(kVK_ANSI_Backslash, 1.5)])
        row(3, home + [(kVK_Return, 2.25)])
      } else {
        row(2, top)
        row(3, home + unit([kVK_ANSI_Backslash]))
        keys.append(.init(kVK_Return, x: 13.5, y: 2, width: 1.5, height: 2, lowerInset: 0.25))
      }

      let shift: [(Int, Double)] = self == .iso ? [(kVK_Shift, 1.25), (kVK_ISO_Section, 1)] : [(kVK_Shift, 2.25)]
      let lower = unit([
        kVK_ANSI_Z, kVK_ANSI_X, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_B, kVK_ANSI_N, kVK_ANSI_M,
        kVK_ANSI_Comma, kVK_ANSI_Period, kVK_ANSI_Slash,
      ])
      row(
        4,
        shift + lower + (self == .jis ? [(kVK_JIS_Underscore, 1), (kVK_RightShift, 1.75)] : [(kVK_RightShift, 2.75)]),
      )

      let left = unit([kVK_Function, kVK_Control, kVK_Option, kVK_Command])
      let space: [(Int, Double)] = self == .jis ? [(kVK_JIS_Eisu, 1), (kVK_Space, 3), (kVK_JIS_Kana, 1)] : [(
        kVK_Space,
        5,
      )]
      row(5, left + space + unit([kVK_RightCommand, kVK_RightOption, kVK_RightControl, kVK_LeftArrow]))
      keys.append(.init(kVK_UpArrow, x: 13, y: 5, height: 0.5))
      keys.append(.init(kVK_DownArrow, x: 13, y: 5.5, height: 0.5))
      keys.append(.init(kVK_RightArrow, x: 14, y: 5))
      return keys
    }
  }
}
