import Foundation

/// Codable ignores unknown fields, including options nested inside commands.
func decodeExact<T: Codable>(_ type: T.Type, fields: [String: Any]) throws -> T? {
  let source = try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
  let command = try JSONDecoder().decode(type, from: source)
  let native = try JSONSerialization.jsonObject(with: JSONEncoder().encode(command))
  guard try JSONSerialization.data(withJSONObject: native, options: .sortedKeys) == source else { return nil }

  return command
}
