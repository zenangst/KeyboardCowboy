import Foundation

struct LegacyUserModeDefinition: Decodable {
  let id: String
  let name: String
  let isEnabled: Bool

  static func isValidID(_ id: String) -> Bool {
    !id.isEmpty && id == id.trimmingCharacters(in: .whitespacesAndNewlines)
      && id.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
  }
}

public extension ConfigurationFile {
  /// Validated v3 definitions by owning configuration. Their archived flags are not session state.
  var legacyUserModeIDs: [String: Set<String>] {
    Dictionary(grouping: configurations, by: \.id).compactMapValues { matches in
      guard matches.count == 1, let configuration = matches.first,
            LegacyUserModeDefinition.isValidID(configuration.id), let source = configuration.userModes?.source
      else { return nil }

      let bytes = Data(source.utf8)
      guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
            let definitions = try? JSONDecoder().decode([LegacyUserModeDefinition].self, from: bytes),
            definitions.allSatisfy({ LegacyUserModeDefinition.isValidID($0.id) })
      else { return nil }

      let ids = Set(definitions.map(\.id))
      return ids.count == definitions.count ? ids : nil
    }
  }
}
