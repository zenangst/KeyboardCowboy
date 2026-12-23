import Commands
import Foundation
import Migration

public extension ConfigurationDocument.CommandRow {
  internal func unresolvedMode(in ids: Set<String>) -> Self? {
    guard !ids.isEmpty, case .unsupported = content, let legacyPayload, keyboardScriptDigest == nil else { return nil }

    let bytes = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let saved = try? V3UserModeCommand.missingReference(bytes, modeIDs: ids),
          UserModeDefinition.isValidID(saved.modeID), saved.metadata.id.utf8.elementsEqual(id.utf8),
          saved.metadata.isEnabled == isEnabled, let action = UserModeAction(rawValue: saved.action)
    else { return nil }

    return .init(
      id: id, name: name, isEnabled: isEnabled, kind: kind,
      content: .unresolvedUserMode(
        action, modeID: saved.modeID, name: saved.savedName, savedEnabled: saved.savedEnabled, metadata: saved.metadata,
      ), legacyPayload: legacyPayload,
    )
  }

  internal func validatedMode(
    in ids: Set<String>, allowOpaqueToggle: Bool = false,
  ) -> Content? {
    if let native = editableUserMode, ids.contains(native.modeID) { return content }
    guard kind == "builtInCommand", let archive = legacyPayload,
          case let .userMode(action, id, meta) = ConfigurationReader.importedUserMode(archive, modeIDs: ids),
          meta.id == self.id else { return nil }

    switch content {
    case let .legacyUserMode(current, modeID, metadata)
      where current == action && modeID == id && metadata == meta:
      return .userMode(current, modeID: modeID, metadata: metadata)
    case .unsupported where allowOpaqueToggle && action == .toggle:
      return .userMode(action, modeID: id, metadata: meta)
    default: return nil
    }
  }

  var editableUserMode: (action: UserModeAction, modeID: String)? {
    guard kind == "userMode", legacyPayload == nil, !id.isEmpty, !hasConflictingIdentity,
          case let .userMode(action, modeID, metadata) = content,
          UserModeDefinition.isValidID(modeID), metadata.supportsSavedStatusOutput else { return nil }

    return (action, modeID)
  }
}

public extension ConfigurationFile {
  func userModeOptions(configurationID: String) -> [(id: String, name: String)] {
    validatedUserModes[configurationID]?.map { ($0.id, $0.name) } ?? []
  }

  mutating func setUserMode(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?,
    action: ConfigurationDocument.CommandRow.UserModeAction, modeID: String,
  ) throws {
    guard legacyUserModeIDs[address.configurationID]?.contains(modeID) == true else {
      throw ConfigurationWriter.SaveError.unsupportedSource
    }

    var needsReview = false
    try editWorkflow(at: address) { workflow in
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
              let previous = workflow.commands[index].editableUserMode,
              let metadata = workflow.commands[index].content.commandMetadata
        else { throw ConfigurationWriter.SaveError.unsupportedSource }
        guard previous.action != action || previous.modeID != modeID else { return }

        let row = workflow.commands[index]
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: "userMode",
          content: .userMode(action, modeID: modeID, metadata: metadata),
        )
      } else {
        let metadata = Command.Metadata(name: "User Mode")
        workflow.commands.append(.init(
          id: metadata.id, name: metadata.name, isEnabled: true, kind: "userMode",
          content: .userMode(action, modeID: modeID, metadata: metadata),
        ))
      }
      needsReview = workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }
}
