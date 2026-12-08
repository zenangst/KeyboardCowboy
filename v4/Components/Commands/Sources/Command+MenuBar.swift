import ApplicationCatalog

public extension Command {
  /// Persisted menu-bar payload. An absent application means the frontmost app.
  struct MenuBar: MetaDataProviding {
    public let tokens: [Token]
    public var application: ApplicationCatalog.Application?
    public var meta: Metadata

    public init(application: ApplicationCatalog.Application? = nil, tokens: [Token], meta: Metadata = .init()) {
      self.application = application
      self.tokens = tokens
      self.meta = meta
    }

    public var namedPath: [String]? {
      var names: [String] = []
      for token in tokens {
        guard case let .menuItem(name) = token else { return nil }

        names.append(name)
      }
      return names
    }

    public static func isValidMenuItemName(_ name: String) -> Bool {
      name.contains { !$0.isWhitespace }
    }

    public func copy() -> Self {
      Self(application: application, tokens: tokens, meta: meta.copy())
    }
  }
}
