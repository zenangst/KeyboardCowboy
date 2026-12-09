import Carbon

public extension Command {
  /// Fixed v4 playback, or guarded playback of a layout-dependent v3 import.
  struct KeyboardSequence: MetaDataProviding {
    public enum Modifier: String, CaseIterable, Codable, Sendable { case command, control, option, shift }

    public static let supportedLengths = 1 ... 32

    public struct Key: Hashable, Codable, Sendable {
      public let keyCode: UInt16
      public let modifiers: [Modifier]

      public init(keyCode: UInt16, modifiers: [Modifier] = []) {
        self.keyCode = keyCode
        self.modifiers = modifiers
      }

      public var isValid: Bool {
        keyCode < 128 && Set(modifiers).count == modifiers.count && ![
          kVK_Command, kVK_RightCommand, kVK_Control, kVK_RightControl,
          kVK_Option, kVK_RightOption, kVK_Shift, kVK_RightShift, kVK_CapsLock, kVK_Function,
        ].contains(Int(keyCode))
      }
    }

    public let keys: [Key]
    public let legacy: Legacy?
    public var meta: Metadata

    public init(keys: [Key], meta: Metadata = .init()) {
      self.keys = keys
      legacy = nil
      self.meta = meta
    }

    public init(legacy: Legacy, meta: Metadata) {
      // Readers predating legacy playback see an invalid empty fixed sequence.
      keys = []
      self.legacy = legacy
      self.meta = meta
    }

    public var isValid: Bool {
      if let legacy { return keys.isEmpty && legacy.isValid }

      return Self.supportedLengths.contains(keys.count) && keys.allSatisfy(\.isValid)
    }

    public func copy() -> Self {
      var copy = self
      copy.meta = meta.copy()
      return copy
    }
  }
}
