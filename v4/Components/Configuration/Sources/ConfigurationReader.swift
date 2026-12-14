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
        return ConfigurationDocument(source: data, configurations: file.configurations, file: file, upgradedSource: upgraded)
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
    let name = if case let .inputSource(command) = content {
      command.meta.name
    } else {
      metadata["name"] as? String
    }
    let enabled = boolean(metadata["enabled"])
    return .init(id: id, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? kind, isEnabled: enabled,
                 kind: kind, content: content)
  }

  /// Only a fresh v3 import calls this; opaque rows in an existing v4 file stay opaque.
  static func importedUserMode(_ payload: LegacyJSON, modeIDs: Set<String>) -> ConfigurationDocument.CommandRow.Content? {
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
          meta["notification"] == nil || meta["notification"] is NSNull,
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

  static func parseCommandContent(kind: String, payload: Any) -> ConfigurationDocument.CommandRow.Content {
    func decode<T: Decodable>(_ input: Any, as type: T.Type = T.self) throws -> T {
      let data = try JSONSerialization.data(withJSONObject: input, options: [.fragmentsAllowed])
      return try JSONDecoder().decode(type, from: data)
    }

    let fields = payload as? [String: Any] ?? [:]
    let action = fields["kind"] as? String
    if ["openCommand", "scriptCommand"].contains(kind), let meta = fields["meta"] as? [String: Any],
       let option = meta["notification"], !(option is NSNull),
       (try? decode(option, as: Command.Notification.self)) == nil { return .unsupported }

    do {
      switch kind {
      case "textCommand": return try .text(decode(payload))
      case "keyboardCommand":
        guard Set(fields.keys) == ["kind", "meta"],
              let kinds = fields["kind"] as? [String: Any], kinds.count == 1,
              let meta = fields["meta"] as? [String: Any],
              Set(meta.keys).isSubset(of: ["id", "name", "enabled", "delay", "notification", "variableName"])
        else { return .unsupported }

        func compatibleMetadata() throws -> Command.Metadata? {
          let metadata: Command.Metadata = try decode(meta)
          // Neither saved keyboard step reports the legacy name as output or shows legacy notifications.
          guard metadata.variableName == nil, meta["notification"] == nil || meta["notification"] is NSNull,
                metadata.delay.map({ $0 >= 0 && $0 < Double(Int64.max) }) ?? true
          else { return nil }

          return metadata
        }

        if let inputSource = kinds["inputSource"] {
          guard let wrapper = inputSource as? [String: Any], wrapper.count == 1,
                let command = wrapper["command"] as? [String: Any],
                Set(command.keys).isSubset(of: ["id", "name", "inputSourceId"])
          else { return .unsupported }

          struct LegacyInputSource: Decodable {
            let id: String
            let name: String?
            let inputSourceId: String
          }
          let legacy: LegacyInputSource = try decode(command)
          guard var metadata = try compatibleMetadata() else { return .unsupported }

          if metadata.name.isEmpty {
            let name = legacy.name ?? legacy.inputSourceId
            metadata.name = name.isEmpty ? "Change Input Source" : name
          }
          let source = Command.InputSource(inputSourceID: legacy.inputSourceId, meta: metadata)
          return source.isValid ? .inputSource(source) : .unsupported
        }

        guard let key = kinds["key"] as? [String: Any], key.count == 1,
              let command = key["command"] as? [String: Any], command.count == 2,
              let iterations = command["iterations"],
              let shortcuts = command["keyboardShortcuts"] as? [[String: Any]],
              Command.KeyboardSequence.supportedLengths.contains(shortcuts.count),
              shortcuts.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) })
        else { return .unsupported }

        struct LegacyShortcut: Decodable {
          let id: String?
          let key: String
          let modifiers: [String]?
        }
        typealias Playback = Command.KeyboardSequence.LayoutPlayback
        let count = try max(1, decode(iterations, as: Int.self))
        let decoded: [LegacyShortcut] = try decode(shortcuts)
        guard let metadata = try compatibleMetadata() else { return .unsupported }

        var keys: [Playback.Key] = []
        for shortcut in decoded {
          let names = shortcut.modifiers ?? []
          let modifiers = names.compactMap(Playback.Key.Modifier.init(rawValue:))
          guard modifiers.count == names.count else { return .unsupported }

          keys.append(.init(label: shortcut.key, modifiers: modifiers))
        }
        if count == 1, keys.count == 1, let key = keys.first, key.modifiers.isEmpty, let code = key.fixedKeyCode {
          return .keyboardSequence(.init(keys: [.init(keyCode: code)], meta: metadata))
        }
        let sequence = Command.KeyboardSequence(layoutPlayback: .init(keys: keys, iterations: count), meta: metadata)
        return sequence.isValid ? .keyboardSequence(sequence) : .unsupported
      case "runShortcut": return try .shortcut(decode(payload))
      case "scriptCommand":
        let command: Command.Script = try decode(payload)
        return command.isSupportedInlineAppleScript || command.isSupportedAppleScriptFile ? .script(command) : .unsupported
      case "mouseCommand":
        let command: Command.Mouse = try decode(payload)
        return command.isSupportedSavedClick ? .mouse(command) : .unsupported
      case "menuBarCommand":
        let command: Command.MenuBar = try decode(payload)
        return command.isSupportedSavedMenuPath ? .menuBar(command) : .unsupported
      case "uiElementCommand":
        guard let predicates = fields["predicates"] as? [[String: Any]], predicates.count == 1,
              let predicate = predicates.first, predicate["id"] is String,
              let kind = predicate["kind"] as? String, let role = Command.UIElement.Role(rawValue: kind),
              let compare = predicate["compare"] as? [String: Any], compare.count == 1,
              let equals = compare["equals"] as? [String: Any], equals.isEmpty,
              let properties = predicate["properties"] as? [String], properties.count == 1,
              let property = Command.UIElement.Property(rawValue: properties[0]),
              let value = predicate["value"] as? String, let meta = fields["meta"] else { return .unsupported }

        // A wildcard keeps its unresolved role until the unique target is verified at runtime.
        let command = try Command.UIElement(role: role, property: property, value: value, meta: decode(meta))
        return command.isValid ? .uiElement(command) : .unsupported
      case "openCommand": return try .open(decode(payload))
      case "applicationCommand" where fields["action"] as? String == "peek":
        guard Set(fields.keys).isSubset(of: ["action", "application", "modifiers", "meta"]),
              let application = fields["application"] as? [String: Any],
              let bundleID = application["bundleIdentifier"] as? String, ConfigurationFile.isKeyboardPeekTarget(bundleID),
              application["displayName"] == nil || application["displayName"] is String || application["displayName"] is NSNull,
              let meta = fields["meta"] as? [String: Any],
              Set(meta.keys).isSubset(of: ["id", "name", "enabled", "delay", "notification", "variableName"])
        else { return .unsupported }

        if let rawModifiers = fields["modifiers"], !(rawModifiers is NSNull) {
          let supported = ConfigurationFile.keyboardPeekModifiers.map(\.rawValue)
          guard let names = rawModifiers as? [String], names.allSatisfy({ $0 == "addToStage" || supported.contains($0) }) else { return .unsupported }
        }
        guard var command = try? decode(payload, as: Command.Application.self) else { return .unsupported }

        if let notification = meta["notification"], !(notification is NSNull) {
          guard let value = try? decode(notification, as: Command.Notification.self) else { return .unsupported }

          command.meta.notification = value
        }
        return .application(command)
      case "applicationCommand":
        return try .application(decode(payload))
      case "windowFocusCommand": return try .windowFocus(decode(payload))
      case "windowTilingCommand" where action.flatMap(Command.WindowTiling.Kind.init(rawValue:)) != nil:
        return try .windowTiling(decode(payload))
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
        return try .windowManagement(decode(normalized))
      case "systemCommand" where action.flatMap(Command.WindowSystem.Kind.init(rawValue:)) != nil:
        return try .windowSystem(decode(payload))
      case "systemCommand" where action == "dismissNotification":
        guard let meta = fields["meta"] else { return .invalid("Missing notification command metadata.") }

        return try .dismissNotification(decode(meta))
      case "systemCommand" where action == "activateLastApplication":
        guard let meta = fields["meta"] else { return .invalid("Missing Activate Last Application metadata.") }

        return try .activateLastApplication(decode(meta))
      case "systemCommand":
        let dockAction = action.flatMap(ConfigurationDocument.CommandRow.DockAction.init(rawValue:))
        guard dockAction != nil || action == "showNotificationCenter",
              Set(fields.keys) == ["kind", "meta"], let meta = fields["meta"] as? [String: Any],
              Set(meta.keys).isSubset(of: ["id", "name", "enabled", "delay", "notification", "variableName"])
        else { return .unsupported }

        var metadata: Command.Metadata = try decode(meta)
        // The shared metadata decoder tolerates unknown notification values.
        if let notification = meta["notification"], !(notification is NSNull) {
          metadata.notification = try decode(notification)
        }
        if let dockAction { return .dock(dockAction, metadata: metadata) }

        return .showNotificationCenter(metadata)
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

          let focus = try Command.AppFocus(
            bundleIdentifier: legacy.bundleIdentifer, tiling: tiling, createNewWindow: legacy.createNewWindow,
            hideOtherApps: legacy.hideOtherApps, meta: decode(meta),
          )
          return focus.isValid ? .appFocus(focus) : .unsupported
        }
        guard let tidy = kinds["tidy"] else { return .unsupported }

        let command = (tidy as? [String: Any])?["command"] as? [String: Any] ?? [:]
        if let rules = command["rules"], let meta = fields["meta"] {
          return try .windowTidy(.init(rules: decode(rules), meta: decode(meta)))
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
