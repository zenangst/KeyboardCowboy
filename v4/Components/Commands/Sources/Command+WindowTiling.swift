public extension Command {
  /// Supported payloads from the `windowTilingCommand` envelope.
  struct WindowTiling: MetaDataProviding {
    public enum Kind: String, Codable, Sendable { case fill }

    public var kind: Kind
    public var meta: Metadata

    public init(kind: Kind, meta: Metadata = .init()) {
      self.kind = kind
      self.meta = meta
    }

    public func copy() -> Self {
      Self(kind: kind, meta: meta.copy())
    }
  }
}
