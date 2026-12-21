import Carbon
import CoreGraphics
import IOKit.hidsystem
import KeyCodeSystem

public extension Keyboard {
  struct Shortcut: Sendable {
    public let key: String
    public let modifiers: [Modifier]

    public init(key: String, modifiers: [Modifier] = []) {
      self.key = key
      self.modifiers = modifiers
    }

    public func eventFlags(for code: CGKeyCode) -> CGEventFlags {
      KeyCodeSystem.legacyOutputFlags(
        label: key,
        code: code,
        modifiers: modifiers.reduce(into: []) { $0.formUnion($1.flags) },
      )
    }
  }

  enum Modifier: Sendable {
    case leftShift, rightShift, leftControl, rightControl, leftOption, rightOption, leftCommand, rightCommand
    case function, capsLock

    fileprivate var flags: CGEventFlags {
      switch self {
      case .leftShift: [.maskShift, deviceFlag(NX_DEVICELSHIFTKEYMASK)]
      case .rightShift: [.maskShift, deviceFlag(NX_DEVICERSHIFTKEYMASK)]
      case .leftControl: [.maskControl, deviceFlag(NX_DEVICELCTLKEYMASK)]
      case .rightControl: [.maskControl, deviceFlag(NX_DEVICERCTLKEYMASK)]
      case .leftOption: [.maskAlternate, deviceFlag(NX_DEVICELALTKEYMASK)]
      case .rightOption: [.maskAlternate, deviceFlag(NX_DEVICERALTKEYMASK)]
      case .leftCommand: [.maskCommand, deviceFlag(NX_DEVICELCMDKEYMASK)]
      case .rightCommand: [.maskCommand, deviceFlag(NX_DEVICERCMDKEYMASK)]
      case .function: .maskSecondaryFn
      case .capsLock: .maskAlphaShift
      }
    }
  }
}

private func deviceFlag(_ mask: Int32) -> CGEventFlags {
  CGEventFlags(rawValue: UInt64(mask))
}
