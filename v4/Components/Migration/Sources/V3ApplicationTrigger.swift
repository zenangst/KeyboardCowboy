import Foundation

public enum V3ApplicationTrigger {
  public static func bindings<Entry: Codable>(from data: Data) throws -> [Entry]? {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          root.count == 1, root["application"] != nil else { return nil }

    return try decodeExact([String: [Entry]].self, fields: root)?["application"]
  }

  /// The document reader checks duplicate object keys before decoding.
  public static func singleActivation(from data: Data) throws -> (bundle: String, contexts: Set<String>)? {
    guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          envelope.count == 1, let entries = envelope["application"] as? [[String: Any]],
          entries.count == 1, let entry = entries.first,
          Set(entry.keys) == ["id", "contexts", "application"], entry["id"] is String,
          let contexts = entry["contexts"] as? [String], !contexts.isEmpty,
          Set(contexts).count == contexts.count, Set(contexts).isSubset(of: ["launched", "frontMost"]),
          let app = entry["application"] as? [String: String],
          Set(app.keys).isSubset(of: ["bundleIdentifier", "bundleName", "displayName", "path"]),
          app["bundleName"] != nil, app["path"] != nil, let bundle = app["bundleIdentifier"] else { return nil }

    return (bundle, Set(contexts))
  }
}
