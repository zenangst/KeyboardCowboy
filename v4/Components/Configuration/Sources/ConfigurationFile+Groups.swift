import Foundation

public extension ConfigurationFile {
  mutating func appendGroup(id: String, name: String, to configurationID: String) throws {
    guard let configuration = Self.uniqueIndex(configurationID, in: configurations),
          !id.isEmpty, !configurations[configuration].groups.contains(where: { $0.id == id })
    else { throw ConfigurationWriter.SaveError.groupNotFound }
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw ConfigurationWriter.SaveError.invalidGroupName
    }

    configurations[configuration].groups.append(.init(
      id: id, name: name, symbol: "folder", color: "#5783D0", isEnabled: true, workflows: [],
    ))
  }

  mutating func renameGroup(_ groupID: String, in configurationID: String, to name: String) throws {
    guard let configuration = Self.uniqueIndex(configurationID, in: configurations),
          let group = Self.uniqueIndex(groupID, in: configurations[configuration].groups)
    else { throw ConfigurationWriter.SaveError.groupNotFound }
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw ConfigurationWriter.SaveError.invalidGroupName
    }

    configurations[configuration].groups[group].name = name
  }
}
