public extension Command {
  /// The persisted payload inside the host's `windowFocusCommand` envelope.
  struct WindowFocus: MetaDataProviding {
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
