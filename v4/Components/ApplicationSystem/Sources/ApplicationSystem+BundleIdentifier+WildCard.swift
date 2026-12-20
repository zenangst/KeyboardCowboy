import ApplicationCatalog

public extension ApplicationSystem.BundleIdentifier {
  typealias WildCard = ApplicationCatalog.WildCard
}

public extension ApplicationCatalog.WildCard {
  var bundleIdentifier: ApplicationSystem.BundleIdentifier {
    ApplicationSystem.BundleIdentifier(rawValue)
  }

  static func == (lhs: Self, rhs: ApplicationSystem.BundleIdentifier) -> Bool {
    lhs.bundleIdentifier == rhs
  }

  static func == (lhs: ApplicationSystem.BundleIdentifier, rhs: Self) -> Bool {
    lhs == rhs.bundleIdentifier
  }
}
