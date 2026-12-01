import CoreGraphics
import IOKit.hidsystem

public extension ModifierRemapping.Modifier {
  /// Decode a `flagsChanged` event for an ordinary modifier. An aggregate
  /// flag without side information cannot distinguish left from right.
  /// If this invalidates a managed press, recover the session rather than
  /// inferring an edge.
  static func transition(keyCode: UInt16, flags: CGEventFlags) -> ModifierRemapping.Event? {
    guard let modifier = allCases.first(where: { $0.keyCode == keyCode }),
          let pressed = modifier.pressed(in: flags) else { return nil }

    return .init(keyCode: keyCode, phase: pressed ? .down : .up)
  }

  /// Replace only this side's physical state with its logical state.
  /// Preserve the opposite side and unrelated flags. Nil means the input
  /// lacks reliable side information; the caller should not rewrite it.
  func replacingPressedState(in flags: CGEventFlags, with logicalPressed: Bool) -> CGEventFlags? {
    guard pressed(in: flags) != nil else { return nil }

    let (aggregate, own, opposite) = masks
    var result = flags.subtracting([aggregate, own])
    if logicalPressed { result.insert(own) }
    if logicalPressed || result.contains(opposite) { result.insert(aggregate) }
    return result
  }

  private func pressed(in flags: CGEventFlags) -> Bool? {
    let (aggregate, own, opposite) = masks
    let hasSide = flags.contains(own) || flags.contains(opposite)
    guard flags.contains(aggregate) == hasSide else { return nil }

    return flags.contains(own)
  }

  private var masks: (aggregate: CGEventFlags, own: CGEventFlags, opposite: CGEventFlags) {
    func side(_ mask: Int32) -> CGEventFlags { .init(rawValue: UInt64(mask)) }
    return switch self {
    case .leftCommand: (.maskCommand, side(NX_DEVICELCMDKEYMASK), side(NX_DEVICERCMDKEYMASK))
    case .rightCommand: (.maskCommand, side(NX_DEVICERCMDKEYMASK), side(NX_DEVICELCMDKEYMASK))
    case .leftShift: (.maskShift, side(NX_DEVICELSHIFTKEYMASK), side(NX_DEVICERSHIFTKEYMASK))
    case .rightShift: (.maskShift, side(NX_DEVICERSHIFTKEYMASK), side(NX_DEVICELSHIFTKEYMASK))
    case .leftOption: (.maskAlternate, side(NX_DEVICELALTKEYMASK), side(NX_DEVICERALTKEYMASK))
    case .rightOption: (.maskAlternate, side(NX_DEVICERALTKEYMASK), side(NX_DEVICELALTKEYMASK))
    case .leftControl: (.maskControl, side(NX_DEVICELCTLKEYMASK), side(NX_DEVICERCTLKEYMASK))
    case .rightControl: (.maskControl, side(NX_DEVICERCTLKEYMASK), side(NX_DEVICELCTLKEYMASK))
    }
  }
}
