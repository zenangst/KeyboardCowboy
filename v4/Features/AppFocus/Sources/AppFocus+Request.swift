import ApplicationCatalog
import WindowFeature

public extension AppFocus {
  struct Request: Sendable {
    public let bundleIdentifier: String
    public let createNewWindow: Bool
    public let hideOtherApps: Bool
    public let tiling: WindowFeature.Window.Tiling.Action?

    public init(
      bundleIdentifier: String, createNewWindow: Bool = true, hideOtherApps: Bool = false,
      tiling: WindowFeature.Window.Tiling.Action? = nil,
    ) {
      self.bundleIdentifier = bundleIdentifier
      self.createNewWindow = createNewWindow
      self.hideOtherApps = hideOtherApps
      self.tiling = tiling
    }

    var targetsCurrent: Bool { bundleIdentifier == ApplicationCatalog.WildCard.current.rawValue }

    func resolve(
      catalog: [ApplicationCatalog.Application], current: ApplicationCatalog.Application?,
      previous: ApplicationCatalog.Application?,
    ) -> ApplicationCatalog.Application? {
      switch bundleIdentifier {
      case ApplicationCatalog.WildCard.current.rawValue: current
      case ApplicationCatalog.WildCard.previous.rawValue: previous
      default: catalog.first { $0.bundleIdentifier == bundleIdentifier }
      }
    }
  }
}
