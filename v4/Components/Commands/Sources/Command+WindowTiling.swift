public extension Command {
  /// Supported payloads from the `windowTilingCommand` envelope.
  struct WindowTiling: MetaDataProviding {
    public enum Kind: String, CaseIterable, Codable, Sendable {
      case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight
      case center, fill, zoom, previousSize
      case arrangeLeftRight, arrangeRightLeft, arrangeTopBottom, arrangeBottomTop
      case arrangeLeftQuarters, arrangeRightQuarters, arrangeTopQuarters, arrangeBottomQuarters
      case arrangeDynamicQuarters, arrangeQuarters
    }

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
