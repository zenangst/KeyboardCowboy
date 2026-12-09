import FileSystem
import Foundation

public extension ModifierRemapping {
  struct LayerDocument: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public var mapping: Mapping?

    public init(mapping: Mapping? = nil) {
      schemaVersion = 1
      self.mapping = mapping
    }

    public struct Mapping: Codable, Equatable, Sendable {
      public var isEnabled: Bool
      public var sourceKeyCode: UInt16
      public var holdMilliseconds: Int
      public var bindings: [MomentaryLayer.Binding]

      public init(isEnabled: Bool, sourceKeyCode: UInt16, holdMilliseconds: Int, bindings: [MomentaryLayer.Binding]) {
        self.isEnabled = isEnabled
        self.sourceKeyCode = sourceKeyCode
        self.holdMilliseconds = holdMilliseconds
        self.bindings = bindings
      }

      public var isValid: Bool { validatedLayer != nil }
      public var enabledLayer: MomentaryLayer? { isEnabled ? validatedLayer : nil }

      private var validatedLayer: MomentaryLayer? {
        MomentaryLayer(sourceKeyCode: sourceKeyCode, holdDuration: .milliseconds(holdMilliseconds), bindings: bindings)
      }

      fileprivate enum CodingKeys: String, CodingKey, CaseIterable {
        case isEnabled, sourceKeyCode, holdMilliseconds, bindings
      }

      public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try values.decode(Bool.self, forKey: .isEnabled)
        sourceKeyCode = try values.decode(UInt16.self, forKey: .sourceKeyCode)
        holdMilliseconds = try values.decode(Int.self, forKey: .holdMilliseconds)
        bindings = try values.decode([StoredBinding].self, forKey: .bindings).map {
          MomentaryLayer.Binding(sourceKeyCode: $0.sourceKeyCode, targetKeyCode: $0.targetKeyCode)
        }
      }

      public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(isEnabled, forKey: .isEnabled)
        try values.encode(sourceKeyCode, forKey: .sourceKeyCode)
        try values.encode(holdMilliseconds, forKey: .holdMilliseconds)
        try values.encode(bindings.map {
          StoredBinding(sourceKeyCode: $0.sourceKeyCode, targetKeyCode: $0.targetKeyCode)
        }, forKey: .bindings)
      }

      fileprivate struct StoredBinding: Codable {
        let sourceKeyCode: UInt16
        let targetKeyCode: UInt16

        enum CodingKeys: String, CodingKey, CaseIterable {
          case sourceKeyCode, targetKeyCode
        }
      }
    }

    fileprivate enum CodingKeys: String, CodingKey, CaseIterable {
      case schemaVersion, mapping
    }
  }

  enum LayerDocumentStore {
    public struct Snapshot: Equatable, Sendable {
      public let document: LayerDocument
      fileprivate let revision: Data?
    }

    public enum Failure: LocalizedError {
      case unsupportedVersion, unsupportedFields, invalidMapping

      public var errorDescription: String? {
        switch self {
        case .unsupportedVersion: "Unsupported momentary layer file version."
        case .unsupportedFields: "Unrecognized fields in the momentary layer file."
        case .invalidMapping: "Choose a positive hold duration and distinct ordinary keys for the layer activator and bindings."
        }
      }
    }

    public static func defaultURL(homeDirectory: URL = .homeDirectory) -> URL {
      homeDirectory.appending(path: ".config/keyboardcowboy/v4/momentary-layer.json")
    }

    public static func load(from url: URL) throws -> Snapshot {
      guard let data = try FileSystem.RevisionedFile.read(at: url) else {
        return Snapshot(document: LayerDocument(), revision: nil)
      }

      let document = try JSONDecoder().decode(LayerDocument.self, from: data)
      try validate(document)

      // Reject unknown settings rather than silently removing them on save.
      let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
      try rejectUnknownFields(fields, allowed: LayerDocument.CodingKeys.allCases)
      if let mapping = fields["mapping"] as? [String: Any] {
        try rejectUnknownFields(mapping, allowed: LayerDocument.Mapping.CodingKeys.allCases)
        if let bindings = mapping["bindings"] as? [[String: Any]] {
          for binding in bindings {
            try rejectUnknownFields(binding, allowed: LayerDocument.Mapping.StoredBinding.CodingKeys.allCases)
          }
        }
      }
      return Snapshot(document: document, revision: data)
    }

    public static func save(_ document: LayerDocument, replacing snapshot: Snapshot, at url: URL) throws -> Snapshot {
      try validate(document)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      let data = try encoder.encode(document)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileSystem.RevisionedFile.save(data, replacing: snapshot.revision, at: url)
      return Snapshot(document: document, revision: data)
    }

    private static func validate(_ document: LayerDocument) throws {
      guard document.schemaVersion == 1 else { throw Failure.unsupportedVersion }

      if let mapping = document.mapping, !mapping.isValid { throw Failure.invalidMapping }
    }

    private static func rejectUnknownFields(_ fields: [String: Any], allowed: [some CodingKey]) throws {
      guard Set(fields.keys).isSubset(of: allowed.map(\.stringValue)) else { throw Failure.unsupportedFields }
    }
  }
}
