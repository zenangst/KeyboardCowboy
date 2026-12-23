import Commands
import Foundation
import Migration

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
        action: ConfigurationDocument.CommandRow.UserModeAction,
      ) -> (String, Command.Metadata)? {
        guard row.isEffectivelyEnabled,
              case let .userMode(saved, id, meta) = row.validatedMode(in: ids, allowOpaqueToggle: true),
              saved == action, meta.isEnabled, meta.delay == nil, meta.variableName == nil else { return nil }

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
    guard group.legacyFields == nil, let modes = group.modeMemberships ?? UserModeDefinition.exact(group.userModes),
          modes.count == 1, let id = modes.first?.id, legacyUserModeIDs[configurationID]?.contains(id) == true
    else { return nil }

    return id
  }

  func originalModeExit(
    _ group: ConfigurationDocument.Group,
    _ workflow: ConfigurationDocument.Workflow,
    configurationID: String,
  ) -> String? {
    guard workflow.hasTrigger, workflow.legacyFields == nil, workflow.metadata == nil,
          workflow.execution == nil || workflow.execution == "serial" || workflow.execution == "concurrent",
          workflow.keyboardShortcuts == nil, workflow.applicationActivationBundleID == nil,
          workflow.applicationCompanionActivation == nil,
          workflow.commands.count == 1, let row = workflow.commands.first, row.isEffectivelyEnabled,
          let ids = legacyUserModeIDs[configurationID],
          case let .userMode(.disable, modeID, metadata) = row.validatedMode(in: ids),
          metadata.delay == nil, metadata.notification == nil, metadata.variableName == nil,
          singleLegacyMode(group, configurationID: configurationID) == modeID,
          let binding = try? workflow.resolvedKeyboardBinding(),
          binding.passthrough == true, binding.allowRepeat == nil, binding.leaderKey == nil,
          binding.holdDuration == nil, binding.keepLastPartialMatch == nil,
          binding.shortcuts.count == 1, binding.shortcuts[0].modifiers == nil else { return nil }

    return modeID
  }
}

struct UserModeDefinition: Codable, Sendable {
  let id: String
  let name: String
  let isEnabled: Bool

  static func archived(_ archive: LegacyJSON?) -> [Self]? {
    guard let archive else { return nil }

    let bytes = Data(archive.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let modes = try? V3UserMode.decode(bytes) else { return nil }

    return modes.map { .init(id: $0.id, name: $0.name, isEnabled: $0.isEnabled) }
  }

  static func exact(_ archive: LegacyJSON?) -> [Self]? {
    guard let archive, let modes = archived(archive), valid(modes),
          (try? ConfigurationWriter.canRoundTrip(Data(archive.source.utf8), as: JSONEncoder().encode(modes))) == true
    else { return nil }

    return modes
  }

  static func valid(_ modes: [Self]) -> Bool {
    modes.allSatisfy { isValidID($0.id) } && Set(modes.map(\.id)).count == modes.count
  }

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
    validatedUserModes.mapValues { Set($0.map(\.id)) }
  }

  internal var validatedUserModes: [String: [UserModeDefinition]] {
    Dictionary(grouping: configurations, by: \.id).compactMapValues { matches in
      guard matches.count == 1, let configuration = matches.first,
            UserModeDefinition.isValidID(configuration.id)
      else { return nil }

      if let modes = configuration.modeDefinitions {
        return configuration.userModes == nil && UserModeDefinition.valid(modes) ? modes : nil
      }
      guard let definitions = UserModeDefinition.archived(configuration.userModes),
            UserModeDefinition.valid(definitions)
      else { return nil }

      return definitions
    }
  }
}
