import Carbon

public extension Command {
  /// Playback of physical keys or key labels resolved against the current layout.
  struct KeyboardSequence: MetaDataProviding {
    public enum Modifier: String, CaseIterable, Codable, Sendable { case command, control, option, shift }

    public static let supportedLengths = 1 ... 32

    public struct Key: Hashable, Codable, Sendable {
      public let shortcutID: String?
      public let keyCode: UInt16
      public let savedModifiers: [Modifier]?
      public var modifiers: [Modifier] { savedModifiers ?? [] }

      public init(keyCode: UInt16, modifiers: [Modifier]? = [], shortcutID: String? = nil) {
        self.shortcutID = shortcutID
        self.keyCode = keyCode
        savedModifiers = shortcutID == nil ? modifiers ?? [] : modifiers
      }

      private enum CodingKeys: String, CodingKey { case shortcutID, keyCode, savedModifiers = "modifiers" }

      public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        shortcutID = try fields.decodeIfPresent(String.self, forKey: .shortcutID)
        keyCode = try fields.decode(UInt16.self, forKey: .keyCode)
        savedModifiers = shortcutID != nil && !fields.contains(.savedModifiers)
          ? nil : try fields.decode([Modifier].self, forKey: .savedModifiers)
      }

      public var isValid: Bool {
        shortcutID != "" && keyCode < 128 && Set(modifiers).count == modifiers.count && ![
          kVK_Command, kVK_RightCommand, kVK_Control, kVK_RightControl,
          kVK_Option, kVK_RightOption, kVK_Shift, kVK_RightShift, kVK_CapsLock, kVK_Function,
        ].contains(Int(keyCode))
      }
    }

    public let keys: [Key]
    public let layoutPlayback: LayoutPlayback?
    public var meta: Metadata

    public init(keys: [Key], meta: Metadata = .init()) {
      self.keys = keys
      layoutPlayback = nil
      self.meta = meta
    }

    public init(layoutPlayback: LayoutPlayback, meta: Metadata) {
      keys = []
      self.layoutPlayback = layoutPlayback
      self.meta = meta
    }

    private enum CodingKeys: String, CodingKey { case keys, layoutPlayback, legacy, meta }

    public init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      keys = try container.decode([Key].self, forKey: .keys)
      meta = try container.decode(Metadata.self, forKey: .meta)
      let playback = try container.decodeIfPresent(LayoutPlayback.self, forKey: .layoutPlayback)
      let oldPlayback = try container.decodeIfPresent(LayoutPlayback.self, forKey: .legacy)
      guard playback == nil || oldPlayback == nil else {
        throw DecodingError.dataCorruptedError(
          forKey: .layoutPlayback,
          in: container,
          debugDescription: "Conflicting keyboard playback records",
        )
      }

      layoutPlayback = playback ?? oldPlayback
    }

    public func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(keys, forKey: .keys)
      try container.encode(meta, forKey: .meta)
      try container.encodeIfPresent(layoutPlayback, forKey: .layoutPlayback)
    }

    public var isValid: Bool {
      if let layoutPlayback { return keys.isEmpty && layoutPlayback.isValid }

      guard Self.supportedLengths.contains(keys.count), keys.allSatisfy(\.isValid) else { return false }

      let ids = keys.compactMap(\.shortcutID)
      return Set(ids).count == ids.count
    }

    public func copy() -> Self {
      var copy = self
      copy.meta = meta.copy()
      return copy
    }
  }
}
