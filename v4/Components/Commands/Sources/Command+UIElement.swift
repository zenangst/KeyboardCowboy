public extension Command {
  /// An exact button match by a single AX attribute.
  struct UIElement: MetaDataProviding {
    public enum Property: String, Codable, Sendable {
      case title, identifier
    }

    public let property: Property
    public let value: String
    public var meta: Metadata

    public init(property: Property, value: String, meta: Metadata) {
      self.property = property
      self.value = value
      self.meta = meta
    }

    public var isValid: Bool {
      Self.isValidMatchValue(value)
    }

    public static func isValidMatchValue(_ value: String) -> Bool {
      value.contains { !$0.isWhitespace } && !value.utf8.contains(0)
    }
  }
}
