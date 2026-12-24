import Carbon

public extension ModifierRemapping {
  enum Modifier: String, CaseIterable, Codable, Sendable {
    case leftCommand, rightCommand
    case leftShift, rightShift
    case leftOption, rightOption
    case leftControl, rightControl
    case function

    public var keyCode: UInt16 {
      switch self {
      case .leftCommand: UInt16(kVK_Command)
      case .rightCommand: UInt16(kVK_RightCommand)
      case .leftShift: UInt16(kVK_Shift)
      case .rightShift: UInt16(kVK_RightShift)
      case .leftOption: UInt16(kVK_Option)
      case .rightOption: UInt16(kVK_RightOption)
      case .leftControl: UInt16(kVK_Control)
      case .rightControl: UInt16(kVK_RightControl)
      case .function: UInt16(kVK_Function)
      }
    }
  }

  enum Source: Hashable, Sendable {
    case modifier(Modifier)
    /// Includes a physical Caps Lock already mapped to Escape by macOS.
    case escape
    case keyCode(UInt16)

    public var keyCode: UInt16 {
      switch self {
      case let .modifier(modifier): modifier.keyCode
      case .escape: UInt16(kVK_Escape)
      case let .keyCode(code): code
      }
    }
  }

  struct Rule: Equatable, Sendable {
    public let source: Source
    public let tapKeyCode: UInt16
    public let holdModifier: Modifier
    public let holdDuration: Duration
    public let sourceFlags: [UInt64]?
    public let tapDuration: Duration?
    public let shortcutOverrides: [Document.DualRoleRule.ShortcutOverride]

    public init?(modifier: Modifier, tapKeyCode: UInt16, holdDuration: Duration) {
      self.init(source: .modifier(modifier), tapKeyCode: tapKeyCode, holdModifier: modifier, holdDuration: holdDuration)
    }

    /// The tap target must not be a modifier. Hold produces the selected logical modifier.
    public init?(
      source: Source,
      tapKeyCode: UInt16,
      holdModifier: Modifier,
      holdDuration: Duration,
      sourceFlags: [UInt64]? = nil,
      tapDuration: Duration? = nil,
      shortcutOverrides: [Document.DualRoleRule.ShortcutOverride] = [],
    ) {
      guard holdDuration > .zero, !Modifier.allCases.contains(where: { $0.keyCode == tapKeyCode }),
            tapKeyCode != UInt16(kVK_CapsLock), tapKeyCode != UInt16(kVK_Function),
            shortcutOverrides.allSatisfy(\.isValid),
            Set(shortcutOverrides.map(\.keyCode)).count == shortcutOverrides.count else { return nil }

      self.source = source
      self.tapKeyCode = tapKeyCode
      self.holdModifier = holdModifier
      self.holdDuration = holdDuration
      self.sourceFlags = sourceFlags
      self.tapDuration = tapDuration
      self.shortcutOverrides = shortcutOverrides
    }
  }
}
