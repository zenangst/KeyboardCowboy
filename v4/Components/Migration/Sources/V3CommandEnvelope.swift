import Commands
import Foundation

/// The document scanner must reject duplicate keys before Foundation collapses them.
public enum V3CommandEnvelope {
  public static func exact<Payload: Codable>(_ data: Data, key: String, as _: Payload.Type) throws -> Payload? {
    let envelope = try JSONDecoder().decode([String: Payload].self, from: data)
    guard envelope.count == 1, let payload = envelope[key] else { return nil }

    // Decode the original bytes, not a normalized copy. Compare every nested option before dropping the archive.
    func normalized(_ bytes: Data) throws -> Data {
      try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: bytes), options: .sortedKeys)
    }
    guard try normalized(data) == normalized(JSONEncoder().encode(envelope)) else { return nil }

    return payload
  }

  public static func preservesNotification(_ data: Data, key: String, current: Command.Notification?) -> Bool {
    guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]],
          let meta = envelope[key]?["meta"] as? [String: Any] else { return false }
    guard let value = meta["notification"], !(value is NSNull) else { return current == nil }
    guard let saved = value as? String else { return false }

    return saved == current?.rawValue
  }

  /// A hint for a separate review, never proof that the script is runnable.
  public static func scriptOutputName(_ data: Data) -> String? {
    guard let archive = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let script = archive["scriptCommand"] as? [String: Any],
          let meta = script["meta"] as? [String: Any],
          let variable = meta["variableName"] as? String, !variable.isEmpty else { return nil }

    return variable
  }
}
