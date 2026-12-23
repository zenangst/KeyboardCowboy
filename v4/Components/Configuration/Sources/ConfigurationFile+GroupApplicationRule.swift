import Foundation
import Migration

extension LegacyJSON {
  var archivedGroupScope: V3GroupScope? {
    let data = Data(source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data) else { return nil }

    return V3GroupScope(data)
  }
}

extension ConfigurationDocument.Group {
  struct ApplicationScope: Codable, Sendable {
    let id: String?
    let allowedBundleIdentifiers: [String]?
    let disallowedBundleIdentifiers: [String]?

    init?(_ rule: ConfigurationFile.GroupApplicationRule, id: String?) {
      self.id = id
      switch rule {
      case .all: return nil
      case let .allow(ids):
        allowedBundleIdentifiers = ids
        disallowedBundleIdentifiers = nil
      case let .disallow(ids):
        allowedBundleIdentifiers = nil
        disallowedBundleIdentifiers = ids
      }
    }

    var rule: ConfigurationFile.GroupApplicationRule? {
      switch (allowedBundleIdentifiers, disallowedBundleIdentifiers) {
      case let (ids?, nil): .allow(ids)
      case let (nil, ids?): .disallow(ids)
      default: nil
      }
    }
  }

  mutating func convertApplicationScope() {
    guard let rule, let saved = rule.archivedGroupScope, saved.list != .bundleIdentifiers,
          let converted = ConfigurationFile.GroupApplicationRule(saved),
          let scope = ApplicationScope(converted, id: saved.id),
          (try? ConfigurationWriter.canRoundTrip(Data(rule.source.utf8), as: JSONEncoder().encode(scope))) == true
    else { return }

    applicationScope = scope
    self.rule = nil
  }
}

public extension ConfigurationFile {
  enum GroupApplicationRule: Equatable, Sendable {
    case all
    case allow([String])
    case disallow([String])

    static func decode(_ value: LegacyJSON?) -> Self? {
      guard let value else { return .all }

      return value.archivedGroupScope.flatMap(Self.init)
    }

    init?(_ scope: V3GroupScope) {
      self = scope.list == .disallowedBundleIdentifiers ? .disallow(scope.bundles) : .allow(scope.bundles)
      guard isValid else { return nil }
    }

    func encoded(preserving legacy: LegacyJSON?) -> LegacyJSON? {
      let original = legacy.map { Data($0.source.utf8) }
      let data: Data?
      switch self {
      case .all: return nil
      case let .allow(identifiers):
        data = try? V3GroupScope.encode(identifiers, excluding: false, preserving: original)
      case let .disallow(identifiers):
        data = try? V3GroupScope.encode(identifiers, excluding: true, preserving: original)
      }
      return LegacyJSON(data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}")
    }

    var isValid: Bool {
      let identifiers: [String]
      switch self {
      case .all: return true
      case let .allow(values), let .disallow(values): identifiers = values
      }
      return !identifiers.isEmpty && identifiers.allSatisfy(ConfigurationFile.isExactBundleID)
        && Set(identifiers).count == identifiers.count
    }
  }
}
