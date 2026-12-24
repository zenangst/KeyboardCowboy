import CoreGraphics
import IOKit.hidsystem

public extension ModifierRemapping.Modifier {
  /// Decode a `flagsChanged` event for an ordinary modifier. An aggregate
  /// flag without side information cannot distinguish left from right.
  /// If this invalidates a managed press, recover the session rather than
  /// inferring an edge.
  static func transition(keyCode: UInt16, flags: CGEventFlags) -> ModifierRemapping.Event? {
    guard let modifier = allCases.first(where: { $0 != .function && $0.keyCode == keyCode }),
          let pressed = modifier.pressed(in: flags) else { return nil }

    return .init(keyCode: keyCode, phase: pressed ? .down : .up)
  }

  /// Replace only this side's physical state with its logical state.
  /// Preserve the opposite side and unrelated flags. Nil means the input
  /// lacks reliable side information; the caller should not rewrite it.
  func replacingPressedState(in flags: CGEventFlags, with logicalPressed: Bool) -> CGEventFlags? {
    guard self != .function else { return nil }
    guard pressed(in: flags) != nil else { return nil }

    let mask = masks
    var result = flags.subtracting([mask.aggregate, mask.own])
    if logicalPressed { result.insert(mask.own) }
    if logicalPressed || result.contains(mask.opposite) { result.insert(mask.aggregate) }
    return result
  }

  private func pressed(in flags: CGEventFlags) -> Bool? {
    let mask = masks
    let hasSide = flags.contains(mask.own) || flags.contains(mask.opposite)
    guard flags.contains(mask.aggregate) == hasSide else { return nil }

    return flags.contains(mask.own)
  }

  private struct Masks {
    let aggregate: CGEventFlags
    let own: CGEventFlags
    let opposite: CGEventFlags

    init(_ aggregate: CGEventFlags, _ own: Int32, _ opposite: Int32) {
      self.aggregate = aggregate
      self.own = .init(rawValue: UInt64(own))
      self.opposite = .init(rawValue: UInt64(opposite))
    }
  }

  private var masks: Masks {
    switch self {
    case .leftCommand: .init(.maskCommand, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK)
    case .rightCommand: .init(.maskCommand, NX_DEVICERCMDKEYMASK, NX_DEVICELCMDKEYMASK)
    case .leftShift: .init(.maskShift, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK)
    case .rightShift: .init(.maskShift, NX_DEVICERSHIFTKEYMASK, NX_DEVICELSHIFTKEYMASK)
    case .leftOption: .init(.maskAlternate, NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK)
    case .rightOption: .init(.maskAlternate, NX_DEVICERALTKEYMASK, NX_DEVICELALTKEYMASK)
    case .leftControl: .init(.maskControl, NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK)
    case .rightControl: .init(.maskControl, NX_DEVICERCTLKEYMASK, NX_DEVICELCTLKEYMASK)
    case .function: .init(.maskSecondaryFn, 0, 0)
    }
  }
}
