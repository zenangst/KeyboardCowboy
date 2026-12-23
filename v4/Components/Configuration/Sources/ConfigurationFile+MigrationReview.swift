import CryptoKit
import Foundation

public extension ConfigurationDocument.CommandRow {
  /// Display evidence only. Review and acceptance still require a unique, current file identity.
  struct MigrationDiagnostic: Sendable {
    public let originalSource: String
    public let shortcutTarget: UUID?
  }

  var migrationDiagnostic: MigrationDiagnostic? {
    guard let legacyPayload else { return nil }

    return .init(
      originalSource: legacyPayload.source,
      shortcutTarget: editableRunShortcut.flatMap { UUID(uuidString: $0.shortcutIdentifier) },
    )
  }
}

public extension ConfigurationFile {
  enum MigrationReviewError: Error {
    case commandNotFound
    case sourceChanged
    case acceptanceRequiresVerification
    case commandNotReviewable
    case sourceInEvidence
    case ambiguousIdentity
  }

  /// Updates review data only; this does not alter command payloads or activation.
  mutating func setMigrationReview(
    at address: ConfigurationWriter.WorkflowAddress,
    commandID: String,
    status: ConfigurationDocument.CommandRow.MigrationReview.Status,
    accepted: Bool = false,
    evidence: [String] = [],
    registrations: (String) -> [GuardedApplicationLaunch.Registration] = { _ in [] },
  ) throws {
    guard !commandID.isEmpty, Self.hasUniqueWorkflow(at: address, in: self) else {
      throw MigrationReviewError.ambiguousIdentity
    }

    let snapshot = self
    try editWorkflow(at: address) { workflow in
      let matches = workflow.commands.indices.filter { workflow.commands[$0].id == commandID }
      guard matches.count == 1, let index = matches.first else {
        if matches.count > 1 { throw MigrationReviewError.ambiguousIdentity }
        throw MigrationReviewError.commandNotFound
      }

      let command = workflow.commands[index]
      guard let source = command.legacyPayload?.source else {
        throw MigrationReviewError.sourceChanged
      }
      guard Self.isReviewable(command, registrations: registrations)
      else { throw MigrationReviewError.commandNotReviewable }
      guard evidence.allSatisfy({ !$0.contains(source) }) else { throw MigrationReviewError.sourceInEvidence }

      let digest = try snapshot.reviewDigest(command, source: source, at: address)
      if accepted {
        guard status == .verified, let previous = command.migrationReview, previous.status == .verified else {
          throw MigrationReviewError.acceptanceRequiresVerification
        }
        guard previous.sourceDigest == digest else { throw MigrationReviewError.sourceChanged }
      }
      workflow.commands[index].migrationReview = .init(
        sourceDigest: digest,
        status: status, accepted: accepted, evidence: evidence,
      )
    }
  }

  func migrationReview(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String,
    registrations: (String) -> [GuardedApplicationLaunch.Registration] = { _ in [] },
  ) throws -> ConfigurationDocument.CommandRow.MigrationReview? {
    guard Self.hasUniqueWorkflow(at: address, in: self) else { throw MigrationReviewError.ambiguousIdentity }

    let commands = try workflow(at: address).commands
    guard let row = Self.uniqueCommand(commandID, in: commands) else {
      if commands.filter({ $0.id == commandID }).count > 1 { throw MigrationReviewError.ambiguousIdentity }
      throw MigrationReviewError.commandNotFound
    }
    guard let review = row.migrationReview, Self.isReviewable(row, registrations: registrations),
          let source = row.legacyPayload?.source,
          try review.sourceDigest == reviewDigest(row, source: source, at: address) else { return nil }

    return review
  }

  func canReviewMigrationCommand(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String,
    registrations: (String) -> [GuardedApplicationLaunch.Registration] = { _ in [] },
  ) -> Bool {
    guard Self.hasUniqueWorkflow(at: address, in: self),
          let workflow = try? workflow(at: address),
          let command = Self.uniqueCommand(commandID, in: workflow.commands) else { return false }

    return Self.isReviewable(command, registrations: registrations)
  }

  private static func hasUniqueWorkflow(
    at address: ConfigurationWriter.WorkflowAddress,
    in file: ConfigurationFile,
  ) -> Bool {
    guard !address.configurationID.isEmpty, !address.groupID.isEmpty, !address.workflowID.isEmpty,
          let configuration = ConfigurationFile.uniqueIndex(address.configurationID, in: file.configurations),
          let group = ConfigurationFile.uniqueIndex(address.groupID, in: file.configurations[configuration].groups)
    else { return false }

    return ConfigurationFile.uniqueIndex(
      address.workflowID,
      in: file.configurations[configuration].groups[group].workflows,
    ) != nil
  }

  private static func uniqueCommand(
    _ id: String, in commands: [ConfigurationDocument.CommandRow],
  ) -> ConfigurationDocument.CommandRow? {
    guard let index = ConfigurationFile.uniqueIndex(id, in: commands) else { return nil }

    return commands[index]
  }

  private static func isReviewable(
    _ command: ConfigurationDocument.CommandRow, registrations: (String) -> [GuardedApplicationLaunch.Registration],
  ) -> Bool {
    guard !command.id.isEmpty, command.kind != nil, command.legacyPayload != nil,
          !command.hasConflictingIdentity else { return false }

    switch command.content {
    case .unsupported, .invalid, .unresolvedUserMode, .unresolvedCommandLine, .selectionProducer, .outputJXA,
         .appFocus, .workspace,
         .assignWorkspace, .moveWorkspace, .previousWorkspace:
      return false
    case let .shortcut(shortcut):
      return UUID(uuidString: shortcut.shortcutIdentifier) != nil
    case .application, .open:
      return command.applicationDestinationIssue(includeDisabled: true, registrations: registrations) == nil
    default:
      return true
    }
  }

  /// Show the same native settings that the review binds, without copying sibling payloads or review state.
  func migrationProjection(at address: ConfigurationWriter.WorkflowAddress, commandID: String) throws -> String {
    guard let c = Self.uniqueIndex(address.configurationID, in: configurations),
          let g = Self.uniqueIndex(address.groupID, in: configurations[c].groups)
    else { throw MigrationReviewError.ambiguousIdentity }

    var configuration = configurations[c]
    var group = configuration.groups[g]
    var workflow = try workflow(at: address)
    guard var row = Self.uniqueCommand(commandID, in: workflow.commands)
    else { throw MigrationReviewError.commandNotFound }

    struct Projection: Encodable {
      let commandOrder: [String]
      let configuration: ConfigurationDocument.Configuration
    }
    let order = workflow.commands.map(\.id)
    row.legacyPayload = nil
    row.migrationReview = nil
    workflow.commands = [row]
    group.workflows = [workflow]
    configuration.groups = [group]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(Projection(commandOrder: order, configuration: configuration))
    guard let json = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }

    return json
  }

  private func reviewDigest(
    _ command: ConfigurationDocument.CommandRow,
    source: String,
    at address: ConfigurationWriter.WorkflowAddress,
  ) throws -> Data {
    let projection = try migrationProjection(at: address, commandID: command.id)
    return try Data(SHA256.hash(data: JSONEncoder().encode([source, projection])))
  }
}
