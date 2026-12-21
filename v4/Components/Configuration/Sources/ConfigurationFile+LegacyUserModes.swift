import Commands
import Foundation

public extension ConfigurationFile.ImportedKeyboardRoute {
  final class ModeSwitch: Codable, Equatable, Sendable {
    public let toggleID: String
    public let disableID: String
    public let notification: Command.Metadata
    private let disableCommandID: String
    private let savedHold: Double

    init?(_ workflow: ConfigurationDocument.Workflow, ids: Set<String>, hold: Double) {
      guard workflow.execution == "concurrent", workflow.legacyFields == nil, workflow.metadata == nil,
            workflow.keyboardShortcuts == nil, workflow.applicationActivationBundleID == nil,
            workflow.applicationCompanionActivation == nil,
            workflow.commands.count >= 2, workflow.commands.dropFirst(2).allSatisfy({ $0.isEnabled == false }),
            Set(workflow.commands.map(\.id)).count == workflow.commands.count else { return nil }

      func command(
        _ row: ConfigurationDocument.CommandRow,
        action: ConfigurationDocument.CommandRow.LegacyUserModeAction,
      ) -> (String, Command.Metadata)? {
        guard row.kind == "builtInCommand", row.isEffectivelyEnabled, let archive = row.legacyPayload,
              case let .legacyUserMode(saved, id, meta) = ConfigurationReader.importedUserMode(archive, modeIDs: ids),
              saved == action, meta.id == row.id, meta.isEnabled, meta.delay == nil,
              meta.variableName == nil else { return nil }

        switch row.content {
        case let .legacyUserMode(current, modeID, metadata)
          where current == saved && modeID == id && metadata == meta: break
        case .unsupported where action == .toggle: break
        default: return nil
        }
        return (id, meta)
      }

      guard let toggle = command(workflow.commands[0], action: .toggle), toggle.1.notification != nil,
            let disable = command(workflow.commands[1], action: .disable), disable.1.notification == nil,
            toggle.0 != disable.0 else { return nil }

      toggleID = toggle.0
      disableID = disable.0
      notification = toggle.1
      disableCommandID = disable.1.id
      savedHold = hold
    }

    public static func == (lhs: ModeSwitch, rhs: ModeSwitch) -> Bool {
      lhs.toggleID == rhs.toggleID && lhs.disableID == rhs.disableID && lhs.notification == rhs.notification &&
        lhs.disableCommandID == rhs.disableCommandID && lhs.savedHold == rhs.savedHold
    }
  }
}

extension ConfigurationFile {
  func singleLegacyMode(_ group: ConfigurationDocument.Group, configurationID: String) -> String? {
    guard let modes = group.userModes, group.legacyFields == nil else { return nil }

    let data = Data(modes.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let objects = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], objects.count == 1,
          Set(objects[0].keys) == ["id", "name", "isEnabled"],
          let definitions = try? JSONDecoder().decode([LegacyUserModeDefinition].self, from: data),
          let id = definitions.first?.id, legacyUserModeIDs[configurationID]?.contains(id) == true else { return nil }

    return id
  }

  func originalModeExit(
    _ group: ConfigurationDocument.Group,
    _ workflow: ConfigurationDocument.Workflow,
    configurationID: String,
  ) -> String? {
    guard let trigger = workflow.trigger, workflow.legacyFields == nil, workflow.metadata == nil,
          workflow.execution == nil || workflow.execution == "serial" || workflow.execution == "concurrent",
          workflow.keyboardShortcuts == nil, workflow.applicationActivationBundleID == nil,
          workflow.applicationCompanionActivation == nil,
          workflow.commands.count == 1, let row = workflow.commands.first, row.isEffectivelyEnabled,
          row.kind == "builtInCommand",
          case let .legacyUserMode(.disable, modeID, metadata) = row.content, metadata.id == row.id,
          metadata.delay == nil, metadata.notification == nil, metadata.variableName == nil,
          let archive = row.legacyPayload, let ids = legacyUserModeIDs[configurationID],
          case let .legacyUserMode(.disable, savedID, savedMetadata) = ConfigurationReader.importedUserMode(
            archive,
            modeIDs: ids,
          ),
          savedID == modeID, savedMetadata == metadata,
          singleLegacyMode(group, configurationID: configurationID) == modeID,
          let envelope = try? JSONSerialization.jsonObject(with: Data(trigger.source.utf8)) as? [String: Any],
          envelope.count == 1,
          let fields = envelope["keyboardShortcuts"] as? [String: Any], Set(fields.keys) == [
            "shortcuts",
            "passthrough",
          ],
          let pass = fields["passthrough"] as? NSNumber, CFGetTypeID(pass) == CFBooleanGetTypeID(), pass.boolValue,
          let keys = fields["shortcuts"] as? [[String: Any]], keys.count == 1,
          Set(keys[0].keys).isSubset(of: ["id", "key"]) else { return nil }

    return modeID
  }
}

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
  /// A manual entry must not activate a mode override, suppress a fallback or bypass a paired switch.
  static func sessionModeExits(in approved: [String: ImportedKeyboardRoute]) -> [String: String] {
    var reserved = Set<String>()
    for route in approved.values {
      if let mode = route.requiredModeID { reserved.insert(mode) }
      if let mode = route.desktopFallback?.inactiveModeID { reserved.insert(mode) }
      if let pair = route.modeSwitch {
        reserved.insert(pair.toggleID)
        reserved.insert(pair.disableID)
      }
    }
    return approved.compactMapValues { route in
      guard let mode = route.disableModeID, !reserved.contains(mode) else { return nil }

      return mode
    }
  }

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
