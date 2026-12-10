public extension ModifierRemapping {
  /// Validates physical bindings from the archived layer file during workflow import.
  struct MomentaryLayer: Equatable, Sendable {
    public struct Binding: Equatable, Sendable {
      public let sourceKeyCode: UInt16
      public let targetKeyCode: UInt16

      public init(sourceKeyCode: UInt16, targetKeyCode: UInt16) {
        self.sourceKeyCode = sourceKeyCode
        self.targetKeyCode = targetKeyCode
      }
    }

    public let sourceKeyCode: UInt16
    public let holdDuration: Duration
    public let bindings: [Binding]

    /// Only ordinary macOS virtual keycodes are eligible. The activator,
    /// binding sources, and binding targets must all be distinct.
    public init?(sourceKeyCode: UInt16, holdDuration: Duration, bindings: [Binding]) {
      guard holdDuration > .zero, !bindings.isEmpty, Self.isOrdinaryKey(sourceKeyCode) else { return nil }

      var usedCodes: Set<UInt16> = [sourceKeyCode]
      for binding in bindings {
        guard Self.isOrdinaryKey(binding.sourceKeyCode), Self.isOrdinaryKey(binding.targetKeyCode),
              usedCodes.insert(binding.sourceKeyCode).inserted,
              usedCodes.insert(binding.targetKeyCode).inserted
        else { return nil }
      }
      self.sourceKeyCode = sourceKeyCode
      self.holdDuration = holdDuration
      self.bindings = bindings
    }

    private static func isOrdinaryKey(_ keyCode: UInt16) -> Bool {
      // HIToolbox virtual keycodes, excluding modifiers, Fn, media keys and unassigned codes.
      switch keyCode {
      case 0x00 ... 0x33, 0x35, 0x40 ... 0x41, 0x43, 0x45, 0x47, 0x4B ... 0x4C,
           0x4E ... 0x6B, 0x6D ... 0x6F, 0x71 ... 0x7E: true
      default: false
      }
    }
  }
}
