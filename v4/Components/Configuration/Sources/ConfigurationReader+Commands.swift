import Commands
import CoreFoundation
import Foundation

extension ConfigurationReader {
  private typealias Content = ConfigurationDocument.CommandRow.Content
  private typealias Fields = [String: Any]
  private static func decode<T: Decodable>(_ input: Any, as type: T.Type = T.self) throws -> T {
    let data = try JSONSerialization.data(withJSONObject: input, options: [.fragmentsAllowed])
    return try JSONDecoder().decode(type, from: data)
  }

  static func parseCommandContent(kind: String, payload: Any) -> ConfigurationDocument.CommandRow.Content {
    let fields = payload as? [String: Any] ?? [:]
    if let meta = fields["meta"] as? [String: Any],
       let option = meta["notification"], !(option is NSNull),
       (try? decode(option, as: Command.Notification.self)) == nil { return .unsupported }

    do {
      switch kind {
      case "textCommand": return try .text(decode(payload))
      case "keyboardCommand":
        return try keyboardContent(fields)
      default: return try command(kind, fields: fields, payload: payload)
      }
    } catch {
      return .invalid("Invalid \(kind) payload: \(error)")
    }
  }

  private static func keyboardContent(_ fields: Fields) throws -> Content {
    guard Set(fields.keys) == ["kind", "meta"],
          let kinds = fields["kind"] as? [String: Any], kinds.count == 1,
          let meta = fields["meta"] as? [String: Any],
          Set(meta.keys).isSubset(of: ["id", "name", "enabled", "delay", "notification", "variableName"])
    else { return .unsupported }

    if let inputSource = kinds["inputSource"] { return try inputSourceContent(inputSource, meta: meta) }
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
    guard let metadata = try compatibleMetadata(meta) else { return .unsupported }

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
  }

  private static func compatibleMetadata(_ meta: Fields) throws -> Command.Metadata? {
    let metadata: Command.Metadata = try decode(meta)
    guard metadata.variableName == nil,
          metadata.delay.map({ $0 >= 0 && $0 < Double(Int64.max) }) ?? true
    else { return nil }

    return metadata
  }

  private static func inputSourceContent(_ inputSource: Any, meta: Fields) throws -> Content {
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
    guard var metadata = try compatibleMetadata(meta) else { return .unsupported }

    if metadata.name.isEmpty {
      let name = legacy.name ?? legacy.inputSourceId
      metadata.name = name.isEmpty ? "Change Input Source" : name
    }
    let source = Command.InputSource(inputSourceID: legacy.inputSourceId, meta: metadata)
    return source.isValid ? .inputSource(source) : .unsupported
  }

  private static func command(_ kind: String, fields: Fields, payload: Any) throws -> Content {
    switch kind {
    case "runShortcut": return try .shortcut(decode(payload))
    case "scriptCommand":
      let command: Command.Script = try decode(payload)
      return command.isSupportedInlineAppleScript || command
        .isSupportedAppleScriptFile ? .script(command) : .unsupported
    case "mouseCommand":
      let command: Command.Mouse = try decode(payload)
      return command.isSupportedSavedClick ? .mouse(command) : .unsupported
    case "menuBarCommand":
      let command: Command.MenuBar = try decode(payload)
      return command.isSupportedSavedMenuPath ? .menuBar(command) : .unsupported
    case "uiElementCommand":
      return try uiElement(fields)
    case "openCommand": return try .open(decode(payload))
    case "applicationCommand" where fields["action"] as? String == "peek":
      return peek(fields, payload: payload)
    case "applicationCommand":
      return try .application(decode(payload))
    default: return try windowCommand(kind, fields: fields, payload: payload)
    }
  }

  private static func uiElement(_ fields: Fields) throws -> Content {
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
  }

  private static func peek(_ fields: Fields, payload: Any) -> Content {
    guard Set(fields.keys).isSubset(of: ["action", "application", "modifiers", "meta"]),
          let application = fields["application"] as? [String: Any],
          let bundleID = application["bundleIdentifier"] as? String,
          ConfigurationFile.isKeyboardPeekTarget(bundleID),
          application["displayName"] == nil || application["displayName"] is String ||
          application["displayName"] is NSNull,
          let meta = fields["meta"] as? [String: Any],
          Set(meta.keys).isSubset(of: ["id", "name", "enabled", "delay", "notification", "variableName"])
    else { return .unsupported }

    if let rawModifiers = fields["modifiers"], !(rawModifiers is NSNull) {
      let supported = ConfigurationFile.keyboardPeekModifiers.map(\.rawValue)
      guard let names = rawModifiers as? [String],
            names.allSatisfy({ $0 == "addToStage" || supported.contains($0) }) else { return .unsupported }
    }
    guard let command = try? decode(payload, as: Command.Application.self) else { return .unsupported }

    return .application(command)
  }

  private static func windowCommand(_ kind: String, fields: Fields, payload: Any) throws -> Content {
    let action = fields["kind"] as? String
    switch kind {
    case "windowFocusCommand": return try .windowFocus(decode(payload))
    case "windowTilingCommand" where action.flatMap(Command.WindowTiling.Kind.init(rawValue:)) != nil:
      return try .windowTiling(decode(payload))
    case "windowManagementCommand":
      var normalized = fields
      if var kindFields = fields["kind"] as? [String: Any] {
        for operation in ["move", "increaseSize"] {
          guard var parameters = kindFields[operation] as? Fields,
                parameters["padding"] == nil || parameters["padding"] is NSNull else { continue }

          parameters["padding"] = 0
          kindFields[operation] = parameters
        }
        normalized["kind"] = kindFields
      }
      return try .windowManagement(decode(normalized))
    default: return try systemCommand(kind, fields: fields, payload: payload)
    }
  }

  private static func systemCommand(_ kind: String, fields: Fields, payload: Any) throws -> Content {
    let action = fields["kind"] as? String
    switch kind {
    case "systemCommand" where action.flatMap(Command.WindowSystem.Kind.init(rawValue:)) != nil:
      return try .windowSystem(decode(payload))
    case "systemCommand" where action == "dismissNotification":
      guard let meta = fields["meta"] else { return .invalid("Missing notification command metadata.") }

      return try .dismissNotification(decode(meta))
    case "systemCommand" where action == "activateLastApplication":
      guard let meta = fields["meta"] else { return .invalid("Missing Activate Last Application metadata.") }

      return try .activateLastApplication(decode(meta))
    case "systemCommand":
      return try dockCommand(fields, action: action)
    case "builtInCommand":
      return try repeatCommand(fields)
    case "bundledCommand":
      return try bundledCommand(fields)
    default: return .unsupported
    }
  }

  private static func repeatCommand(_ fields: Fields) throws -> Content {
    guard let kinds = fields["kind"] as? [String: Any], kinds.count == 1,
          let repeatLast = kinds["repeatLastWorkflow"] as? [String: Any], repeatLast.isEmpty
    else { return .unsupported }
    guard let meta = fields["meta"] else { return .invalid("Missing Repeat Last Workflow metadata.") }

    return try .repeatLastWorkflow(decode(meta))
  }

  private static func dockCommand(_ fields: Fields, action: String?) throws -> Content {
    let dockAction = action.flatMap(ConfigurationDocument.CommandRow.DockAction.init(rawValue:))
    guard dockAction != nil || action == "showNotificationCenter",
          Set(fields.keys) == ["kind", "meta"], let meta = fields["meta"] as? [String: Any],
          Set(meta.keys).isSubset(of: ["id", "name", "enabled", "delay", "notification", "variableName"])
    else { return .unsupported }

    let metadata: Command.Metadata = try decode(meta)
    if let dockAction { return .dock(dockAction, metadata: metadata) }

    return .showNotificationCenter(metadata)
  }

  private static func bundledCommand(_ fields: Fields) throws -> Content {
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
  }
}
