import FileSystem
import Foundation

public enum ConfigurationWriter {
  public struct WorkflowAddress: Hashable, Sendable {
    public let configurationID: String
    public let groupID: String
    public let workflowID: String

    public init(configurationID: String, groupID: String, workflowID: String) {
      self.configurationID = configurationID
      self.groupID = groupID
      self.workflowID = workflowID
    }
  }

  public struct Edit: Sendable {
    fileprivate let source: Data
    public let document: ConfigurationDocument
  }

  public enum SaveError: LocalizedError {
    case invalidName
    case workflowNotFound
    case unsupportedSource
    case importRequired
    case importDestinationExists
    case readOnlyLocation
    case conflict
    case coordinationFailed

    public var errorDescription: String? {
      switch self {
      case .invalidName: "Enter a workflow name."
      case .workflowNotFound: "The workflow could not be identified uniquely."
      case .unsupportedSource: "The configuration contains data that cannot be safely rewritten."
      case .importRequired: "Import the legacy configuration before editing it."
      case .importDestinationExists: "A v4 configuration already exists. Import will not overwrite it."
      case .readOnlyLocation: "Only the default v4 workflow file can be edited."
      case .conflict: "The configuration changed on disk. Review the latest configuration before saving again."
      case .coordinationFailed: "The configuration file could not be coordinated for saving."
      }
    }
  }

  public static func prepareActivationApproval(in snapshot: ConfigurationDocument) async throws -> Edit {
    try await prepareEdit(in: snapshot) { $0.requiresActivationReview = false }
  }

  @concurrent public static func prepareEdit(
    in snapshot: ConfigurationDocument, update: @Sendable (inout ConfigurationFile) throws -> Void,
  ) async throws -> Edit {
    guard var file = snapshot.file else { throw SaveError.importRequired }

    let baseline = try file.encoded()
    // Codable ignores unknown keys, and normalizing JSON can collapse duplicate keys.
    guard LegacyJSONSource.hasUniqueObjectKeys(in: snapshot.source),
          try normalizedJSON(snapshot.source) == normalizedJSON(baseline)
    else {
      throw SaveError.unsupportedSource
    }

    try update(&file)
    let bytes = try file.encoded()
    if bytes == baseline {
      return Edit(source: snapshot.source, document: snapshot)
    }
    return Edit(source: snapshot.source, document: try ConfigurationReader.parse(bytes))
  }

  private static func normalizedJSON(_ data: Data) throws -> Data {
    try JSONSerialization.data(withJSONObject: ConfigurationReader.jsonObject(data), options: [.sortedKeys])
  }

  /// Compare the original bytes inside the coordinated write, then replace
  /// the existing v4 file atomically. No file is created on conflict.
  public static func save(_ edit: Edit, at location: ConfigurationLocation) throws {
    guard location.isDefault else { throw SaveError.readOnlyLocation }

    do {
      try FileSystem.RevisionedFile.save(edit.document.source, replacing: edit.source, at: location.url)
    } catch let error as FileSystem.RevisionedFile.Failure {
      switch error {
      case .conflict: throw SaveError.conflict
      case .readOnly: throw SaveError.readOnlyLocation
      case .coordinationFailed: throw SaveError.coordinationFailed
      }
    }
  }
}
