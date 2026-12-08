import ApplicationCatalog
import Foundation

public extension Command {
  /// Persisted open-command payload. Paths are retained without normalization.
  struct Open: MetaDataProviding {
    public let application: ApplicationCatalog.Application?
    public var path: String
    public let reuseBrowserTab: Bool?
    public var meta: Metadata

    public init(
      application: ApplicationCatalog.Application? = nil, path: String, reuseBrowserTab: Bool? = nil,
      meta: Metadata = Metadata(),
    ) {
      self.application = application
      self.path = path
      self.reuseBrowserTab = reuseBrowserTab
      self.meta = meta
    }

    public func copy() -> Open {
      Open(application: application, path: path, reuseBrowserTab: reuseBrowserTab, meta: meta.copy())
    }

    /// The Service accepts literal local paths or HTTP(S), not custom schemes.
    public var literalURL: URL? {
      guard !path.utf8.contains(0) else { return nil }

      if path.hasPrefix("/") || path.hasPrefix("~/") {
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
      }
      if let url = URL(string: path), url.isFileURL {
        let host = url.host?.lowercased() ?? ""
        guard host.isEmpty || host == "localhost", url.path.hasPrefix("/"),
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
              !url.path.utf8.contains(0) else { return nil }

        return URL(fileURLWithPath: url.path)
      }

      return Self.webURL(path)
    }

    public static func webURL(_ value: String) -> URL? {
      guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
            ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty else { return nil }

      return url
    }

    public static func canEditSafariTabReuse(path: String, application: ApplicationCatalog.Application?) -> Bool {
      application?.bundleIdentifier.lowercased() == "com.apple.safari"
        && !path.utf8.contains(0) && webURL(path) != nil
    }

    public static func isBundleIdentifier(_ value: String) -> Bool {
      let characters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
      let parts = value.split(separator: ".", omittingEmptySubsequences: false)
      return parts.count >= 2 && parts.allSatisfy { !$0.isEmpty && $0.unicodeScalars.allSatisfy(characters.contains) }
    }
  }
}
