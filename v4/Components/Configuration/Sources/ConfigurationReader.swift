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

        let file = try decoder.decode(ConfigurationFile.self, from: data)
        return ConfigurationDocument(source: data, configurations: file.configurations, file: file)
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
      return .init(id: path, name: "Invalid command", isEnabled: nil, kind: nil,
                   content: .invalid("Expected exactly one command key."))
    }

    let content = parseCommandContent(kind: kind, payload: payload)
    let fields = payload as? [String: Any]
    let textKind = (fields?["kind"] as? [String: Any])?["insertText"] as? [String: Any]
    let textPayload = kind == "textCommand" ? textKind?["_0"] as? [String: Any] : nil
    let metadata = (fields?["meta"] ?? textPayload?["meta"]) as? [String: Any] ?? [:]
    let id = metadata["id"] as? String ?? path
    let name = metadata["name"] as? String
    let enabled = boolean(metadata["enabled"])
    return .init(id: id, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? kind, isEnabled: enabled,
                 kind: kind, content: content)
  }

  private static func parseCommandContent(kind: String, payload: Any) -> ConfigurationDocument.CommandRow.Content {
    func decode<T: Decodable>(_ input: Any, as type: T.Type = T.self) throws -> T {
      let data = try JSONSerialization.data(withJSONObject: input, options: [.fragmentsAllowed])
      return try JSONDecoder().decode(type, from: data)
    }

    let fields = payload as? [String: Any] ?? [:]
    let action = fields["kind"] as? String
    do {
      switch kind {
      case "textCommand": return .text(try decode(payload))
      case "runShortcut": return .shortcut(try decode(payload))
      case "scriptCommand":
        let command: Command.Script = try decode(payload)
        return command.isSupportedInlineAppleScript ? .script(command) : .unsupported
      case "mouseCommand":
        let command: Command.Mouse = try decode(payload)
        return command.isSupportedSavedClick ? .mouse(command) : .unsupported
      case "menuBarCommand":
        let command: Command.MenuBar = try decode(payload)
        return command.isSupportedSavedMenuPath ? .menuBar(command) : .unsupported
      case "uiElementCommand":
        guard let predicates = fields["predicates"] as? [[String: Any]], predicates.count == 1,
              let predicate = predicates.first, predicate["id"] is String, predicate["kind"] as? String == "button",
              let compare = predicate["compare"] as? [String: Any], compare.count == 1,
              let equals = compare["equals"] as? [String: Any], equals.isEmpty,
              let properties = predicate["properties"] as? [String], properties.count == 1,
              let property = Command.UIElement.Property(rawValue: properties[0]),
              let value = predicate["value"] as? String, let meta = fields["meta"] else { return .unsupported }

        let command = try Command.UIElement(property: property, value: value, meta: decode(meta))
        return command.isValid ? .uiElement(command) : .unsupported
      case "openCommand": return .open(try decode(payload))
      case "applicationCommand" where fields["action"] as? String != "peek":
        return .application(try decode(payload))
      case "windowFocusCommand": return .windowFocus(try decode(payload))
      case "windowTilingCommand" where action.flatMap(Command.WindowTiling.Kind.init(rawValue:)) != nil:
        return .windowTiling(try decode(payload))
      case "windowManagementCommand":
        var normalized = fields
        if var kindFields = fields["kind"] as? [String: Any] {
          for operation in ["move", "increaseSize"] {
            if var parameters = kindFields[operation] as? [String: Any],
               parameters["padding"] == nil || parameters["padding"] is NSNull {
              parameters["padding"] = 0
              kindFields[operation] = parameters
            }
          }
          normalized["kind"] = kindFields
        }
        return .windowManagement(try decode(normalized))
      case "systemCommand" where action.flatMap(Command.WindowSystem.Kind.init(rawValue:)) != nil:
        return .windowSystem(try decode(payload))
      case "systemCommand" where action == "dismissNotification":
        guard let meta = fields["meta"] else { return .invalid("Missing notification command metadata.") }

        return .dismissNotification(try decode(meta))
      case "systemCommand" where action == "activateLastApplication":
        guard let meta = fields["meta"] else { return .invalid("Missing Activate Last Application metadata.") }

        return try .activateLastApplication(decode(meta))
      case "builtInCommand":
        guard let kinds = fields["kind"] as? [String: Any], kinds.count == 1,
              let repeatLast = kinds["repeatLastWorkflow"] as? [String: Any], repeatLast.isEmpty
        else { return .unsupported }
        guard let meta = fields["meta"] else { return .invalid("Missing Repeat Last Workflow metadata.") }

        return try .repeatLastWorkflow(decode(meta))
      case "bundledCommand":
        guard let kinds = fields["kind"] as? [String: Any], kinds.count == 1 else { return .unsupported }

        if let appFocus = kinds["appFocus"] {
          struct LegacyAppFocus: Decodable {
            let bundleIdentifer: String
            let hideOtherApps: Bool
            let tiling: String?
            let createNewWindow: Bool?
          }
          guard let command = (appFocus as? [String: Any])?["command"], let meta = fields["meta"]
          else { return .invalid("Invalid App Focus payload.") }

          let legacy: LegacyAppFocus = try decode(command)
          let tiling = legacy.tiling.flatMap(Command.AppFocus.Tiling.init(rawValue:))
          guard legacy.tiling == nil || tiling != nil else { return .unsupported }

          let focus = Command.AppFocus(
            bundleIdentifier: legacy.bundleIdentifer, tiling: tiling, createNewWindow: legacy.createNewWindow,
            hideOtherApps: legacy.hideOtherApps, meta: try decode(meta),
          )
          return focus.isValid ? .appFocus(focus) : .unsupported
        }
        guard let tidy = kinds["tidy"] else { return .unsupported }

        let command = (tidy as? [String: Any])?["command"] as? [String: Any] ?? [:]
        if let rules = command["rules"], let meta = fields["meta"] {
          return .windowTidy(.init(rules: try decode(rules), meta: try decode(meta)))
        }
        return .invalid("Invalid Window Tidy payload.")
      default: return .unsupported
      }
    } catch {
      return .invalid("Invalid \(kind) payload: \(error)")
    }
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
      return (children ?? []).enumerated().map { Row(fields: $0.element, path: "\(path).\(key.stringValue)[\($0.offset)]") }
    }

    private func invalid(_ key: some CodingKey) -> ReadError {
      .invalidDocument("Missing or invalid value at \(path).\(key.stringValue).")
    }
  }
}
