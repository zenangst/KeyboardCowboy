import Commands
import CoreFoundation
import Foundation

public enum ConfigurationReader {
  public enum ReadError: LocalizedError {
    case missingFile(URL)
    case unreadableFile(URL, String)
    case invalidDocument(String)
    case watchFailed(String)

    public var errorDescription: String? {
      switch self {
      case let .missingFile(url): "Configuration file not found: \(url.lastPathComponent)"
      case let .unreadableFile(url, reason): "Could not read \(url.lastPathComponent): \(reason)"
      case let .invalidDocument(reason): "Invalid workflow configuration: \(reason)"
      case let .watchFailed(reason): "Could not watch configuration: \(reason)"
      }
    }
  }

  public static func load(from url: URL) throws -> ConfigurationDocument {
    try parse(read(from: url))
  }

  public static func read(from url: URL) throws -> Data {
    do {
      return try Data(contentsOf: url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
      throw ReadError.missingFile(url)
    } catch {
      throw ReadError.unreadableFile(url, error.localizedDescription)
    }
  }

  public static func parse(_ data: Data) throws -> ConfigurationDocument {
    let root = try jsonObject(data)
    if root is [String: Any] {
      do {
        struct Version: Decodable { let schemaVersion: Int }
        let decoder = JSONDecoder()
        let version = try decoder.decode(Version.self, from: data).schemaVersion
        guard version == ConfigurationFile.currentVersion else {
          throw ReadError.invalidDocument("Unsupported workflow schema version \(version).")
        }

        let applicationUpgrade = try ApplicationModifierMigration.upgradedFile(data)
        let playbackUpgrade = KeyboardPlaybackMigration.upgradedFile(applicationUpgrade ?? data) ?? applicationUpgrade
        let upgraded = try reparseRetainedCommands(in: playbackUpgrade ?? data) ?? playbackUpgrade
        let file = try decoder.decode(ConfigurationFile.self, from: upgraded ?? data)
        return ConfigurationDocument(
          source: data,
          configurations: file.configurations,
          file: file,
          upgradedSource: upgraded,
        )
      } catch let error as ReadError {
        throw error
      } catch {
        throw ReadError.invalidDocument(error.localizedDescription)
      }
    }
    return try parseLegacy(root, source: data)
  }

  static func jsonObject(_ data: Data) throws -> Any {
    do {
      return try JSONSerialization.jsonObject(with: data)
    } catch {
      throw ReadError.invalidDocument(error.localizedDescription)
    }
  }

  static func parseLegacy(
    _ root: Any, source data: Data, groupOnly: Bool = false,
  ) throws -> ConfigurationDocument {
    guard let rows = root as? [[String: Any]] else {
      throw ReadError.invalidDocument("Expected an array of configurations.")
    }

    if groupOnly {
      let groups = try rows.enumerated().map { index, fields in
        try parseGroup(Row(fields: fields, path: "legacyGroups[\(index)]"))
      }
      let configuration = ConfigurationDocument.Configuration(
        id: "legacy-default", name: "Default Configuration", groups: groups,
      )
      return ConfigurationDocument(source: data, configurations: [configuration], file: nil)
    }
    let configurations = try rows.enumerated().map { configurationIndex, fields in
      typealias Keys = ConfigurationDocument.Configuration.LegacyKeys
      let row = Row(fields: fields, path: "configurations[\(configurationIndex)]")
      return try ConfigurationDocument.Configuration(
        id: row.requiredString(Keys.id), name: row.requiredString(Keys.name),
        groups: row.children(Keys.groups, required: true).map(parseGroup),
      )
    }
    return ConfigurationDocument(source: data, configurations: configurations, file: nil)
  }

  static func isGroupOnly(_ root: Any) -> Bool {
    guard let rows = root as? [[String: Any]], !rows.isEmpty else { return false }

    typealias Keys = ConfigurationDocument.Group.LegacyKeys
    let groupsKey = ConfigurationDocument.Configuration.LegacyKeys.groups.stringValue
    return rows.allSatisfy { $0[groupsKey] == nil }
      && rows.contains { row in
        [Keys.workflows, .symbol, .color, .disabled, .rule].contains { row[$0.stringValue] != nil }
      }
  }

  private static func parseGroup(_ row: Row) throws -> ConfigurationDocument.Group {
    typealias Keys = ConfigurationDocument.Group.LegacyKeys
    return try .init(
      id: row.optional(Keys.id, as: String.self) ?? row.path,
      name: row.requiredString(Keys.name),
      symbol: row.optional(Keys.symbol, as: String.self) ?? "folder",
      color: row.optional(Keys.color, as: String.self) ?? "#000",
      isEnabled: !(row.bool(Keys.disabled) ?? false),
      workflows: row.children(Keys.workflows).map(parseWorkflow),
    )
  }

  private static func parseWorkflow(_ row: Row) throws -> ConfigurationDocument.Workflow {
    typealias Keys = ConfigurationDocument.Workflow.LegacyKeys
    let commands = try row.optional(Keys.commands, as: [Any].self) ?? []
    return try .init(
      id: row.optional(Keys.id, as: String.self) ?? row.path,
      name: row.requiredString(Keys.name),
      isEnabled: row.bool(Keys.enabled) ?? !(row.bool(Keys.disabled) ?? false),
      commands: commands.enumerated().map { index, command in
        parseCommand(command, path: "\(row.path).\(Keys.commands.stringValue)[\(index)]")
      },
    )
  }

  private static func parseCommand(_ value: Any, path: String) -> ConfigurationDocument.CommandRow {
    guard let envelope = value as? [String: Any], envelope.count == 1, let (kind, payload) = envelope.first else {
      return .init(
        id: path,
        name: "Invalid command",
        isEnabled: nil,
        kind: nil,
        content: .invalid("Expected exactly one command key."),
      )
    }

    let content = parseCommandContent(kind: kind, payload: payload)
    let fields = payload as? [String: Any]
    let textKind = (fields?["kind"] as? [String: Any])?["insertText"] as? [String: Any]
    let textPayload = kind == "textCommand" ? textKind?["_0"] as? [String: Any] : nil
    let metadata = (fields?["meta"] ?? textPayload?["meta"]) as? [String: Any] ?? [:]
    let id = metadata["id"] as? String ?? path
    let name = if case let .inputSource(command) = content {
      command.meta.name
    } else {
      metadata["name"] as? String
    }
    let enabled = boolean(metadata["enabled"])
    return .init(
      id: id,
      name: name.flatMap { $0.isEmpty ? nil : $0 } ?? kind,
      isEnabled: enabled,
      kind: kind,
      content: content,
    )
  }

  /// Only a fresh v3 import calls this; opaque rows in an existing v4 file stay opaque.
  static func importedUserMode(
    _ payload: LegacyJSON, modeIDs: Set<String>,
  ) -> ConfigurationDocument.CommandRow.Content? {
    let bytes = Data(payload.source.utf8)
    guard let envelope = try? jsonObject(bytes) as? [String: Any], envelope.count == 1,
          let fields = envelope["builtInCommand"] as? [String: Any], Set(fields.keys) == ["kind", "meta"],
          let kind = fields["kind"] as? [String: Any], kind.count == 1,
          let userMode = kind["userMode"] as? [String: Any], Set(userMode.keys) == ["action", "mode"],
          let actionName = userMode["action"] as? String,
          let action = ConfigurationDocument.CommandRow.LegacyUserModeAction(rawValue: actionName),
          let mode = userMode["mode"] as? [String: Any], Set(mode.keys) == ["id", "name", "isEnabled"],
          let meta = fields["meta"] as? [String: Any],
          Set(meta.keys).isSubset(of: ["id", "name", "enabled", "delay", "notification", "variableName"]),
          meta["notification"] == nil || meta["notification"] is NSNull ||
          (meta["notification"] as? String).flatMap(Command.Notification.init(rawValue:)) != nil,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let modeBytes = try? JSONSerialization.data(withJSONObject: mode),
          let definition = try? JSONDecoder().decode(LegacyUserModeDefinition.self, from: modeBytes),
          modeIDs.contains(definition.id),
          let metadataBytes = try? JSONSerialization.data(withJSONObject: meta),
          let metadata = try? JSONDecoder().decode(Command.Metadata.self, from: metadataBytes),
          !metadata.id.isEmpty, metadata.supportsSavedStatusOutput
    else { return nil }

    return .legacyUserMode(action, modeID: definition.id, metadata: metadata)
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }

    return number.boolValue
  }

  private struct Row {
    let fields: [String: Any]
    let path: String

    func optional<T>(_ key: some CodingKey, as _: T.Type) throws -> T? {
      guard let value = fields[key.stringValue], !(value is NSNull) else { return nil }
      guard let result = value as? T else { throw invalid(key) }

      return result
    }

    func requiredString(_ key: some CodingKey) throws -> String {
      guard let result = try optional(key, as: String.self) else { throw invalid(key) }

      return result
    }

    func bool(_ key: some CodingKey) throws -> Bool? {
      guard let value = fields[key.stringValue], !(value is NSNull) else { return nil }
      guard let result = ConfigurationReader.boolean(value) else { throw invalid(key) }

      return result
    }

    func children(_ key: some CodingKey, required: Bool = false) throws -> [Row] {
      let children = try optional(key, as: [[String: Any]].self)
      if required, children == nil { throw invalid(key) }
      return (children ?? []).enumerated().map { Row(
        fields: $0.element,
        path: "\(path).\(key.stringValue)[\($0.offset)]",
      ) }
    }

    private func invalid(_ key: some CodingKey) -> ReadError {
      .invalidDocument("Missing or invalid value at \(path).\(key.stringValue).")
    }
  }
}
