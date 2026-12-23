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
      case sidebar, visibleSidebarRows, sidebarVisibleFirst
    }

    public var predicateID: String?
    public var searchScope: SearchScope?
    /// Zero-based AXRows position, checked against the exact label on a visible miss.
    public var preferredSidebarRow: Int?
    private let savedRole: Role?
    public var role: Role { savedRole ?? .button }
    public let property: Property
    public let value: String
    public var meta: Metadata

    enum CodingKeys: String, CodingKey {
      case savedRole = "role"
      case predicateID, property, value, meta, searchScope, preferredSidebarRow
    }

    public init(role: Role = .button, property: Property, value: String, meta: Metadata) {
      savedRole = role == .button ? nil : role
      self.property = property
      self.value = value
      self.meta = meta
    }

    public var isValid: Bool {
      if let preferredSidebarRow, searchScope != .sidebarVisibleFirst || preferredSidebarRow < 0 { return false }
      return (role == .staticText ? property == .value : property != .value && searchScope == nil) && Self
        .isValidMatchValue(value)
    }

    public static func isValidMatchValue(_ value: String) -> Bool {
      value.contains { !$0.isWhitespace } && !value.utf8.contains(0)
    }
  }
}
