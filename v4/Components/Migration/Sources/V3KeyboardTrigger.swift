import Foundation

public enum V3KeyboardTrigger {
  case layoutInspection, inactiveModeFallback

  /// The document reader must reject duplicate keys before JSONSerialization collapses them.
  public func singleShortcut<Shortcut: Decodable>(from data: Data) throws -> Shortcut? {
    typealias Fields = [String: Any]
    guard let root = try JSONSerialization.jsonObject(with: data) as? Fields,
          let fields = root["keyboardShortcuts"] as? Fields,
          let keys = fields["shortcuts"] as? [Fields], keys.count == 1 else { return nil }

    if self == .inactiveModeFallback {
      guard root.count == 1, Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat", "passthrough"]),
            Set(keys[0].keys).isSubset(of: ["id", "key", "modifiers"]) else { return nil }

      for (name, value) in fields where name != "shortcuts" {
        guard CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
      }
    }
    return try JSONDecoder().decode(Shortcut.self, from: JSONSerialization.data(withJSONObject: keys[0]))
  }
}
