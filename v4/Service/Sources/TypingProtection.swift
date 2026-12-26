import Carbon
import CoreGraphics
import MachPortSystem

struct TypingProtection {
  private var lastDown: UInt64?
  private var inStreak = false

  static let letters: Set<UInt16> = Set([
    kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G,
    kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N,
    kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U,
    kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z,
  ].map(UInt16.init))

  static func isTypingKeyDown(_ input: MachPortSystem.InterceptedEvent, flags: CGEventFlags) -> Bool {
    let shortcutModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
    guard input.type == .keyDown, input.event.type == .keyDown, !input.isRepeat,
          input.keyCode == input.logicalKeyCode, flags.isDisjoint(with: shortcutModifiers) else { return false }

    // Use physical text-producing positions without reading characters from the event.
    switch Int(input.keyCode) {
    case kVK_Return, kVK_Tab: return false
    case kVK_ANSI_A ... kVK_ANSI_Grave, kVK_JIS_Yen, kVK_JIS_Underscore, kVK_JIS_KeypadComma,
         kVK_ANSI_KeypadDecimal, kVK_ANSI_KeypadMultiply, kVK_ANSI_KeypadPlus, kVK_ANSI_KeypadDivide,
         kVK_ANSI_KeypadMinus, kVK_ANSI_KeypadEquals, kVK_ANSI_Keypad0 ... kVK_ANSI_Keypad7,
         kVK_ANSI_Keypad8, kVK_ANSI_Keypad9: return true
    default: return false
    }
  }

  mutating func recordDown(at timestamp: UInt64) -> Bool {
    defer { lastDown = timestamp }
    guard let lastDown, timestamp >= lastDown else {
      inStreak = false
      return false
    }

    let gap = timestamp - lastDown
    inStreak = inStreak ? gap < 200_000_000 : gap <= 150_000_000
    return inStreak
  }
}
