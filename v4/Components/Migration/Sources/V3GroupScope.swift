import Foundation

/// The document reader checks duplicate keys before decoding and lossless round trips before publication.
public struct V3GroupScope: Sendable {
  public enum List: String, Sendable {
    case allowedBundleIdentifiers, disallowedBundleIdentifiers, bundleIdentifiers
  }

  public let id: String?
  public let list: List
  public let bundles: [String]

  public init?(_ data: Data) {
    guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

    let keys = Set(fields.keys).subtracting(["id"])
    guard keys.count == 1, let key = keys.first, let list = List(rawValue: key),
          let bundles = fields[key] as? [String] else { return nil }

    id = fields["id"] as? String
    self.list = list
    self.bundles = bundles
  }

  /// Schema-1 edits retain the original identity even when its representation is not native.
  public static func encode(_ bundles: [String], excluding: Bool, preserving original: Data?) throws -> Data {
    let list: List = excluding ? .disallowedBundleIdentifiers : .allowedBundleIdentifiers
    var fields: [String: Any] = [list.rawValue: bundles]
    if let original, let saved = try? JSONSerialization.jsonObject(with: original) as? [String: Any] {
      fields["id"] = saved["id"]
    }
    return try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
  }
}

public struct V3UserMode: Decodable, Sendable {
  public let id: String
  public let name: String
  public let isEnabled: Bool

  public static func decode(_ data: Data) throws -> [Self] {
    try JSONDecoder().decode([Self].self, from: data)
  }
}
