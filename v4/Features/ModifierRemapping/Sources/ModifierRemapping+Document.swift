import FileSystem
import Foundation

public extension ModifierRemapping {
  struct Document: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public var mapping: Mapping?

    public init(mapping: Mapping? = nil) {
      schemaVersion = 1
      self.mapping = mapping
    }

    public struct Mapping: Codable, Equatable, Sendable {
      public var isEnabled: Bool
      public var modifier: Modifier
      public var tapKeyCode: UInt16
      public var holdMilliseconds: Int

      public init(isEnabled: Bool, modifier: Modifier, tapKeyCode: UInt16, holdMilliseconds: Int) {
        self.isEnabled = isEnabled
        self.modifier = modifier
        self.tapKeyCode = tapKeyCode
        self.holdMilliseconds = holdMilliseconds
      }

      public var isValid: Bool { validatedRule != nil }
      public var enabledRule: Rule? { isEnabled ? validatedRule : nil }

      private var validatedRule: Rule? {
        guard tapKeyCode < 128, (1 ... 2000).contains(holdMilliseconds) else { return nil }
        return Rule(modifier: modifier, tapKeyCode: tapKeyCode, holdDuration: .milliseconds(holdMilliseconds))
      }
    }
  }

  enum DocumentStore {
    public struct Snapshot: Equatable, Sendable {
      public let document: Document
      private let revision: Data?

      fileprivate init(document: Document, revision: Data?) {
        self.document = document
        self.revision = revision
      }

      fileprivate func save(_ data: Data, at url: URL) throws {
        try FileSystem.RevisionedFile.save(data, replacing: revision, at: url)
      }
    }

    public enum Failure: LocalizedError {
      case unsupportedVersion, unsupportedFields, invalidMapping

      public var errorDescription: String? {
        switch self {
        case .unsupportedVersion: "Unsupported modifier remapping file version."
        case .unsupportedFields: "Unrecognized fields in the modifier remapping file."
        case .invalidMapping: "Choose a non-modifier key code (0–127) and a hold duration of 1–2000 ms."
        }
      }
    }

    public static func defaultURL(homeDirectory: URL = .homeDirectory) -> URL {
      homeDirectory.appending(path: ".config/keyboardcowboy/v4/modifier-remaps.json")
    }

    public static func parse(_ data: Data) throws -> Document {
      // Reject unknown settings rather than silently removing them on save.
      let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
      let document = try JSONDecoder().decode(Document.self, from: data)
      guard document.schemaVersion == 1 else { throw Failure.unsupportedVersion }
      guard Set(fields.keys).isSubset(of: ["schemaVersion", "mapping"]) else { throw Failure.unsupportedFields }
      if let mapping = fields["mapping"] as? [String: Any],
         !Set(mapping.keys).isSubset(of: ["isEnabled", "modifier", "tapKeyCode", "holdMilliseconds"]) {
        throw Failure.unsupportedFields
      }
      try validate(document)
      return document
    }

    public static func load(from url: URL) throws -> Snapshot {
      guard let data = try FileSystem.RevisionedFile.read(at: url) else {
        return Snapshot(document: Document(), revision: nil)
      }
      return Snapshot(document: try parse(data), revision: data)
    }

    public static func save(_ document: Document, replacing snapshot: Snapshot, at url: URL) throws -> Snapshot {
      try validate(document)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      let data = try encoder.encode(document)
      try snapshot.save(data, at: url)
      return Snapshot(document: document, revision: data)
    }

    private static func validate(_ document: Document) throws {
      guard document.schemaVersion == 1 else { throw Failure.unsupportedVersion }
      if let mapping = document.mapping, !mapping.isValid { throw Failure.invalidMapping }
    }
  }
}
