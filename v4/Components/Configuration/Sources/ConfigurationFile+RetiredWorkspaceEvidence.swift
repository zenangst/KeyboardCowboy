import Foundation
import KeyCodeSystem

struct WorkspaceEvidenceRecord: Equatable {
  let index: Int
  let row: Data
  let preventsManualExecution: Bool?
}

extension ConfigurationDocument.CommandRow {
  var isDisabledWorkspaceEvidence: Bool {
    guard !id.isEmpty, isEnabled == false, case .unsupported = content, retiredCommandName == "Workspaces",
          mayCreateWorkspaceBindings, migrationReview == nil, inlineShellRevision == nil,
          keyboardScriptDigest == nil, migratedShellClaimDigest == nil else { return false }

    return true
  }
}

extension ConfigurationDocument.Workflow {
  var retainedWorkspaceEvidenceIndex: Int? {
    guard let id = retainedWorkspaceEvidenceID, let index = ConfigurationFile.uniqueIndex(id, in: commands),
          commands[index].isDisabledWorkspaceEvidence else { return nil }

    return index
  }

  func workspaceEvidenceRecord() throws -> WorkspaceEvidenceRecord? {
    guard retainedWorkspaceEvidenceID != nil else { return nil }
    guard let index = retainedWorkspaceEvidenceIndex else { throw ConfigurationWriter.SaveError.unsupportedSource }

    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let row = try encoder.encode(commands[index])
    return .init(index: index, row: row, preventsManualExecution: preventsManualExecution)
  }

  func verifyProtectedCommands(in candidate: Self) throws {
    guard try workspaceEvidenceRecord() == candidate.workspaceEvidenceRecord()
    else { throw ConfigurationWriter.SaveError.unsupportedSource }
    guard try protectedCommandIdentities() == candidate.protectedCommandIdentities()
    else { throw ConfigurationWriter.SaveError.commandNotFound }
  }

  func protectedCommandIdentities() throws -> Data? {
    let conflicts = commands.filter(\.hasConflictingIdentity)
    guard !conflicts.isEmpty else { return nil }

    return try Self.encodeProtectedCommands(conflicts)
  }

  static func encodeProtectedCommands(_ commands: [ConfigurationDocument.CommandRow]) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(commands)
  }
}

extension ConfigurationFile {
  mutating func retainWorkspaceEvidence(from stored: Self, layout: KeyCodeSystem.Layout.ShortcutLookup) {
    lazy var oldProposals = stored.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    for c in configurations.indices {
      for g in configurations[c].groups.indices {
        for w in configurations[c].groups[g].workflows.indices {
          let row = stored.configurations[c].groups[g].workflows[w]
          let archived = row.commands.filter(\.isDisabledWorkspaceEvidence)
          guard archived.count == 1, let evidence = archived.first, row.importedKeyboardRoute == nil,
                let proposal = oldProposals[row.id], proposal.requiredModeID != nil,
                proposal.keyboardPairDigest != nil || proposal.modeLaunch != nil else { continue }

          configurations[c].groups[g].workflows[w].retainedWorkspaceEvidenceID = evidence.id
          if !stored.executionSupport(for: row).isRunnable {
            configurations[c].groups[g].workflows[w].preventsManualExecution = true
          }
        }
      }
    }
  }

  func workspaceEvidenceRecords() throws -> [ConfigurationWriter.WorkflowAddress: WorkspaceEvidenceRecord] {
    var evidence = [ConfigurationWriter.WorkflowAddress: WorkspaceEvidenceRecord]()
    for configuration in configurations {
      for group in configuration.groups {
        for row in group.workflows {
          guard let record = try row.workspaceEvidenceRecord() else { continue }

          let address = ConfigurationWriter.WorkflowAddress(configurationID: configuration.id, groupID: group.id,
                                                            workflowID: row.id)
          guard evidence.updateValue(record, forKey: address) == nil
          else { throw ConfigurationWriter.SaveError.unsupportedSource }
        }
      }
    }
    return evidence
  }
}
