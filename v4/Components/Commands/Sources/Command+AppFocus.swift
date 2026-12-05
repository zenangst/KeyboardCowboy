public extension Command {
  /// The supported subset of the legacy bundled App Focus command.
  struct AppFocus: MetaDataProviding {
    public enum Tiling: String, Codable, Sendable {
      case fill, center
    }

    public enum Target: Sendable {
      case current, previous, application(String)
    }

    public let bundleIdentifier: String
    public let tiling: Tiling?
    public let createNewWindow: Bool?
    public var meta: Metadata

    public init(
      bundleIdentifier: String, tiling: Tiling? = nil, createNewWindow: Bool? = nil, meta: Metadata = .init(),
    ) {
      self.bundleIdentifier = bundleIdentifier
      self.tiling = tiling
      self.createNewWindow = createNewWindow
      self.meta = meta
    }

    public var target: Target {
      switch bundleIdentifier {
      case "*.*.current": .current
      case "*.*.previous": .previous
      default: .application(bundleIdentifier)
      }
    }

    public var isValid: Bool {
      switch target {
      case .current, .previous: true
      case .application(let id): id.utf8.count <= 255 && Open.isBundleIdentifier(id)
      }
    }
  }
}
