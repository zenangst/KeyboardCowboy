import Foundation

extension ConfigurationFile.LayoutConversion {
  func replacingKey(in archive: LegacyJSON, path: [String]) -> LegacyJSON? {
    func replace(_ value: Any, _ path: ArraySlice<String>) -> Any? {
      if let field = path.first {
        guard var object = value as? [String: Any], let child = object[field], let updated = replace(
          child,
          path.dropFirst(),
        ) else { return nil }

        object[field] = updated
        return object
      }
      guard var keys = value as? [[String: Any]], keys.count == 1,
            keys[0]["key"] as? String == original else { return nil }

      keys[0]["key"] = destination
      return keys
    }
    let data = Data(archive.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let root = try? JSONSerialization.jsonObject(with: data), let updated = replace(root, path[...]),
          let bytes = try? JSONSerialization.data(withJSONObject: updated) else { return nil }

    return String(data: bytes, encoding: .utf8).map(LegacyJSON.init)
  }
}
