public extension Command {
  /// An exact AX attribute match, optionally restricted to a role.
  struct UIElement: MetaDataProviding {
    public enum ButtonPredicate: Codable, Equatable, Sendable {
      case menuDescriptionSuffix(String)
      case anyTitle([String])
    }

    public enum Role: String, Codable, Sendable {
      case button, radioButton, popUpButton, menuButton, staticText
      case wildcard = "*"
    }

    public enum Property: String, Codable, Sendable {
      case title, identifier, description, value
    }

    public enum SearchScope: String, Codable, Sendable {
      case sidebar
    }

    public var searchScope: SearchScope?
    private let savedRole: Role?
    public var role: Role { savedRole ?? .button }
    public let property: Property
    public let value: String
    public var meta: Metadata

    enum CodingKeys: String, CodingKey {
      case savedRole = "role"
      case property, value, meta, searchScope
    }

    public init(role: Role = .button, property: Property, value: String, meta: Metadata) {
      savedRole = role == .button ? nil : role
      self.property = property
      self.value = value
      self.meta = meta
    }

    public var isValid: Bool {
      (role == .staticText ? property == .value : property != .value && searchScope == nil) && Self.isValidMatchValue(value)
    }

    public static func isValidMatchValue(_ value: String) -> Bool {
      value.contains { !$0.isWhitespace } && !value.utf8.contains(0)
    }
  }
}
