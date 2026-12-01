import Foundation

/// The v4-owned, editable on-disk model.
public struct ConfigurationFile: Codable, Sendable {
  public static let currentVersion = 1

  public let schemaVersion: Int
  public var configurations: [ConfigurationDocument.Configuration]
  public var requiresActivationReview: Bool

  public init(configurations: [ConfigurationDocument.Configuration], requiresActivationReview: Bool = true) {
    schemaVersion = Self.currentVersion
    self.configurations = configurations
    self.requiresActivationReview = requiresActivationReview
  }

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(self)
  }

  public mutating func editWorkflow(
    at address: ConfigurationWriter.WorkflowAddress,
    _ edit: (inout ConfigurationDocument.Workflow) throws -> Void,
  ) throws {
    guard let configuration = Self.uniqueIndex(address.configurationID, in: configurations),
          let group = Self.uniqueIndex(address.groupID, in: configurations[configuration].groups),
          let workflow = Self.uniqueIndex(address.workflowID, in: configurations[configuration].groups[group].workflows)
    else { throw ConfigurationWriter.SaveError.workflowNotFound }

    let originalName = configurations[configuration].groups[group].workflows[workflow].name
    try edit(&configurations[configuration].groups[group].workflows[workflow])
    let updatedName = configurations[configuration].groups[group].workflows[workflow].name
    if updatedName != originalName && updatedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      throw ConfigurationWriter.SaveError.invalidName
    }
  }

  private static func uniqueIndex<T: Identifiable>(_ id: String, in values: [T]) -> Int? where T.ID == String {
    let matches = values.indices.filter { values[$0].id == id }
    return matches.count == 1 ? matches.first : nil
  }
}
