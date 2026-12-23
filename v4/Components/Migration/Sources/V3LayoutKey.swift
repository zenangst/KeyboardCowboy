import Foundation

/// Compiler projection only. The caller checks duplicate fields and retains the original archive.
public enum V3LayoutKey {
  case trigger, playback

  public func replacing(_ original: String, with destination: String, in data: Data) -> String? {
    let path = switch self {
    case .trigger: ["keyboardShortcuts", "shortcuts"]
    case .playback: ["keyboardCommand", "kind", "key", "command", "keyboardShortcuts"]
    }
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
            let label = keys[0]["key"] as? String, label.utf8.elementsEqual(original.utf8) else { return nil }

      keys[0]["key"] = destination
      return keys
    }
    guard let root = try? JSONSerialization.jsonObject(with: data), let updated = replace(root, path[...]),
          let bytes = try? JSONSerialization.data(withJSONObject: updated) else { return nil }

    return String(data: bytes, encoding: .utf8)
  }
}
