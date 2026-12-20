import ApplicationCatalog

public extension Command {
  /// The supported subset of the legacy bundled App Focus command.
  struct AppFocus: MetaDataProviding {
    public enum Tiling: String, CaseIterable, Codable, Sendable {
      case fill, center
      case arrangeLeftRight, arrangeRightLeft, arrangeTopBottom, arrangeBottomTop
      case arrangeLeftQuarters, arrangeRightQuarters, arrangeTopQuarters, arrangeBottomQuarters
      case arrangeQuarters, arrangeDynamicQuarters
    }

    public enum Target: Sendable {
      case current, previous, application(String)
    }

    public let bundleIdentifier: String
    public let tiling: Tiling?
    public let createNewWindow: Bool?
    public let hideOtherApps: Bool?
    public var meta: Metadata

    public init(
      bundleIdentifier: String, tiling: Tiling? = nil, createNewWindow: Bool? = nil,
      hideOtherApps: Bool? = nil, meta: Metadata = .init(),
    ) {
      self.bundleIdentifier = bundleIdentifier
      self.tiling = tiling
      self.createNewWindow = createNewWindow
      self.hideOtherApps = hideOtherApps
      self.meta = meta
    }

    public var target: Target {
      switch bundleIdentifier {
      case ApplicationCatalog.WildCard.current.rawValue: .current
      case ApplicationCatalog.WildCard.previous.rawValue: .previous
      default: .application(bundleIdentifier)
      }
    }

    public var isValid: Bool {
      switch target {
      case .current, .previous: true
      case let .application(id): id.utf8.count <= 255 && Open.isBundleIdentifier(id)
      }
    }
  }
}
