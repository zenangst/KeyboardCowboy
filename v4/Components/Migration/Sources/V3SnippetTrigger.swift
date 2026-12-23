import Foundation

public enum V3SnippetTrigger {
  /// The document reader rejects duplicate keys before conversion.
  public static func convert(_ data: Data) throws -> (id: String, text: String)? {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          root.count == 1, let snippet = root["snippet"] as? [String: String], snippet.count == 2,
          let id = snippet["id"], !id.isEmpty, let text = snippet["text"], !text.isEmpty else { return nil }

    return (id, text)
  }
}
