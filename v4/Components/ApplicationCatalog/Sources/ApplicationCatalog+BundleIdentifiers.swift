public extension ApplicationCatalog {
  enum WildCard: String, Codable, Sendable, CaseIterable {
    case any = "*.*.*"
    case current = "*.*.current"
    case previous = "*.*.previous"
  }

  static let defaultWindowManagerIDs: Set<String> = ["bobko.aerospace"]
}
