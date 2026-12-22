import Foundation

public extension ConfigurationFile {
  enum GroupApplicationRule: Equatable, Sendable {
    case all
    case allow([String])
    case disallow([String])

    static func decode(_ value: LegacyJSON?) -> Self? {
      guard let value else { return .all }

      let data = Data(value.source.utf8)
      guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { return nil }

      let keys = Set(object.keys).subtracting(["id"])
      guard keys.count == 1, let key = keys.first, let ids = object[key] as? [String] else { return nil }

      let rule: Self
      switch key {
      case "allowedBundleIdentifiers", "bundleIdentifiers": rule = .allow(ids)
      case "disallowedBundleIdentifiers": rule = .disallow(ids)
      default: return nil
      }
      return rule.isValid ? rule : nil
    }

    func encoded(preserving legacy: LegacyJSON?) -> LegacyJSON? {
      var object: [String: Any] = [:]
      if let legacy, let data = legacy.source.data(using: .utf8),
         let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
         let id = existing["id"] {
        object["id"] = id
      }
      switch self {
      case .all: return nil
      case let .allow(identifiers):
        object["allowedBundleIdentifiers"] = identifiers
      case let .disallow(identifiers):
        object["disallowedBundleIdentifiers"] = identifiers
      }
      let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
      return LegacyJSON(String(data: data, encoding: .utf8) ?? "{}")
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
