import Carbon
import IOKit.hidsystem

public extension ModifierRemapping.Document {
  private static var singleSideFlags: [UInt64] {
    let sides: [(CGEventFlags, Int32)] = [
      (.maskAlternate, NX_DEVICELALTKEYMASK), (.maskAlternate, NX_DEVICERALTKEYMASK),
      (.maskShift, NX_DEVICELSHIFTKEYMASK), (.maskShift, NX_DEVICERSHIFTKEYMASK),
      (.maskCommand, NX_DEVICELCMDKEYMASK), (.maskCommand, NX_DEVICERCMDKEYMASK),
    ]
    return [CGEventFlags.maskNonCoalesced.rawValue] + sides.map {
      CGEventFlags.maskNonCoalesced.union($0.0).rawValue | UInt64($0.1)
    }
  }

  static var legacyEscapeFlags: [UInt64] {
    singleSideFlags + [CGEventFlags.maskNonCoalesced.union(.maskSecondaryFn).rawValue]
  }

  static var legacyTabFlags: [UInt64] {
    singleSideFlags + [NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK].map {
      CGEventFlags.maskNonCoalesced.union(.maskControl).rawValue | UInt64($0)
    }
  }

  /// Raw virtual keycodes from ModifierTriggerMachPortCoordinator. In particular,
  /// zero is a literal keycode, not a system action.
  static let legacyFunctionTranslations: [String: UInt16] = [
    "126": 116, "125": 121, "124": 119, "123": 115, "36": 76,
    "145": 122, "144": 120, "160": 99, "131": 118, "153": 96, "150": 97,
    "114": 98, "176": 100, "115": 101, "113": 109, "111": 103, "110": 111,
    "51": 117, "53": 126,
    "82": 92, "83": 93, "84": 94, "85": 95, "86": 96, "87": 97, "88": 98,
    "89": 99, "90": 100, "91": 101, "96": 0, "71": 0,
  ]

  static var legacyEscape: Mapping {
    var mapping = Mapping(isEnabled: false, source: .escape, tapKeyCode: UInt16(kVK_Escape),
                          holdModifier: .leftControl, holdMilliseconds: 75)
    mapping.tapMilliseconds = 125
    mapping.sourceFlags = legacyEscapeFlags
    return mapping
  }
}

public extension ModifierRemapping.Document.WorkflowHold {
  /// v3 rewrites once, then adds (never clears) Numeric Pad based on the output.
  func decorated(keyCode: UInt16, flags: CGEventFlags) -> (keyCode: UInt16, flags: CGEventFlags) {
    let output = functionTranslations[String(keyCode)] ?? keyCode
    var result = flags.union(.maskSecondaryFn)
    if Self.numericPadKeys.contains(Int(output)) { result.insert(.maskNumericPad) }
    return (output, result)
  }

  private static let numericPadKeys: Set<Int> = [
    kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow, kVK_ANSI_KeypadDecimal,
    kVK_ANSI_KeypadMultiply, kVK_ANSI_KeypadPlus, kVK_ANSI_KeypadClear, kVK_ANSI_KeypadDivide,
    kVK_ANSI_KeypadEnter, kVK_ANSI_KeypadMinus, kVK_ANSI_KeypadEquals, kVK_ANSI_Keypad0,
    kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
    kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8,
    kVK_ANSI_Keypad9, kVK_JIS_KeypadComma,
  ]
}
