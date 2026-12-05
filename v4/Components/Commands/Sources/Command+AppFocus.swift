public extension Command {
  /// The supported explicit-target subset of the legacy bundled App Focus command.
  struct AppFocus: MetaDataProviding {
    public enum Tiling: String, Codable, Sendable {
      case fill, center
    }

    public let bundleIdentifier: String
    public let tiling: Tiling?
    public var meta: Metadata

    public init(bundleIdentifier: String, tiling: Tiling? = nil, meta: Metadata = .init()) {
      self.bundleIdentifier = bundleIdentifier
      self.tiling = tiling
      self.meta = meta
    }

    public var isValid: Bool {
      bundleIdentifier.utf8.count <= 255 && Open.isBundleIdentifier(bundleIdentifier)
    }
  }
}
