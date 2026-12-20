import CryptoKit
import Foundation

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
  ) throws
    -> ConfigurationDocument.CommandRow.MigrationReview? {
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
    in file: ConfigurationFile
  ) -> Bool {
    guard !address.configurationID.isEmpty, !address.groupID.isEmpty, !address.workflowID.isEmpty,
          let configuration = ConfigurationFile.uniqueIndex(address.configurationID, in: file.configurations),
          let group = ConfigurationFile.uniqueIndex(address.groupID, in: file.configurations[configuration].groups)
    else { return false }

    return ConfigurationFile.uniqueIndex(
      address.workflowID,
      in: file.configurations[configuration].groups[group].workflows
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
    case .unsupported, .invalid, .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace:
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
    return try String(
      decoding: encoder.encode(Projection(commandOrder: order, configuration: configuration)),
      as: UTF8.self
    )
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

public extension ConfigurationWriter {
  static func updatingMigrationReview(
    _ draft: LegacyImport,
    at address: WorkflowAddress,
    commandID: String,
    status: ConfigurationDocument.CommandRow.MigrationReview.Status,
    accepted: Bool = false,
    evidence: [String] = [],
    registrations: (String) -> [GuardedApplicationLaunch.Registration] = { _ in [] },
  ) throws -> LegacyImport {
    guard var file = draft.document.file else { throw SaveError.importRequired }

    try file.setMigrationReview(
      at: address, commandID: commandID, status: status, accepted: accepted, evidence: evidence,
      registrations: registrations,
    )
    return try LegacyImport(document: ConfigurationReader.parse(file.encoded()), sourceName: draft.sourceName)
  }

  struct MigrationConflict: Identifiable, Sendable {
    public let id: String
    public let location: String
    public let differences: [FieldDifference]
    public let change: String?

    public struct FieldDifference: Identifiable, Sendable {
      public let field: String
      public let native: String?
      public let incoming: String?
      public var id: String { field }
    }
  }

  /// Compares by stable configuration/group/workflow/command IDs and never mutates either document.
  static func migrationConflicts(
    native: ConfigurationDocument,
    incoming: ConfigurationDocument
  ) -> [MigrationConflict] {
    var conflicts: [MigrationConflict] = []
    let incomingIDs = Set(incoming.configurations.map(\.id))
    for missing in native.configurations where !incomingIDs.contains(missing.id) {
      conflicts.append(.init(
        id: "\(missing.id)/\(conflicts.count)", location: missing.name, differences: [],
        change: "Configuration absent from incoming file; keep native by default.",
      ))
    }
    for configuration in incoming.configurations {
      let oldConfigurations = native.configurations.filter { $0.id == configuration.id }
      let duplicate = oldConfigurations.count > 1 || incoming.configurations.filter { $0.id == configuration.id }
        .count > 1
      guard !duplicate, let oldConfiguration = oldConfigurations.first else {
        conflicts.append(.init(
          id: "\(configuration.id)/\(conflicts.count)", location: configuration.name, differences: [],
          change: duplicate ? "Duplicate configuration ID; this item cannot be matched safely." : "New configuration",
        ))
        continue
      }

      let configurationChanges = parentDifferences(
        oldConfiguration,
        configuration,
        children: \.groups,
        order: "groupOrder"
      )
      if !configurationChanges.isEmpty {
        conflicts.append(.init(
          id: "\(configuration.id)/\(conflicts.count)", location: configuration.name,
          differences: configurationChanges, change: "Configuration changes may affect mode or shortcut ownership.",
        ))
      }
      for missing in oldConfiguration.groups where !configuration.groups.contains(where: { $0.id == missing.id }) {
        conflicts.append(.init(
          id: "\(configuration.id)/\(missing.id)/\(conflicts.count)",
          location: "\(configuration.name) › \(missing.name)",
          differences: [], change: "Group absent from incoming configuration; keep native by default.",
        ))
      }
      for group in configuration.groups {
        let oldGroups = oldConfiguration.groups.filter { $0.id == group.id }
        let duplicate = oldGroups.count > 1 || configuration.groups.filter { $0.id == group.id }.count > 1
        guard !duplicate, let oldGroup = oldGroups.first else {
          conflicts.append(.init(
            id: "\(configuration.id)/\(group.id)/\(conflicts.count)",
            location: "\(configuration.name) › \(group.name)", differences: [],
            change: duplicate ? "Duplicate group ID; this item cannot be matched safely." : "New group",
          ))
          continue
        }

        let groupLocation = "\(configuration.name) › \(group.name)"
        let groupChanges = parentDifferences(oldGroup, group, children: \.workflows, order: "workflowOrder")
        if !groupChanges.isEmpty {
          conflicts.append(.init(
            id: "\(configuration.id)/\(group.id)/\(conflicts.count)", location: groupLocation,
            differences: groupChanges, change: "Group changes may affect when its workflows run.",
          ))
        }
        for missing in oldGroup.workflows where !group.workflows.contains(where: { $0.id == missing.id }) {
          conflicts.append(.init(
            id: "\(configuration.id)/\(group.id)/\(missing.id)/\(conflicts.count)",
            location: "\(groupLocation) › \(missing.name)",
            differences: [], change: "Workflow absent from incoming group; keep native by default.",
          ))
        }
        for workflow in group.workflows {
          let oldWorkflows = oldGroup.workflows.filter { $0.id == workflow.id }
          guard oldWorkflows.count <= 1, group.workflows.filter({ $0.id == workflow.id }).count == 1 else {
            conflicts.append(.init(
              id: "\(configuration.id)/\(group.id)/\(workflow.id)/\(conflicts.count)",
              location: "\(configuration.name) › \(group.name) › \(workflow.name)",
              differences: [], change: "Duplicate workflow ID; this item cannot be matched safely.",
            ))
            continue
          }

          let oldWorkflow = oldWorkflows.first
          let changes = oldWorkflow
            .map { parentDifferences($0, workflow, children: \.commands, order: "commandOrder") } ?? []
          if oldWorkflow == nil || !changes.isEmpty {
            conflicts.append(.init(
              id: "\(configuration.id)/\(group.id)/\(workflow.id)/\(conflicts.count)",
              location: "\(groupLocation) › \(workflow.name)",
              differences: changes,
              change: oldWorkflow == nil ? "New workflow" : "Workflow changes may affect when or how it runs.",
            ))
          }
          for command in workflow.commands {
            let oldCommands = oldWorkflow?.commands.filter { $0.id == command.id } ?? []
            guard oldCommands.count <= 1, workflow.commands.filter({ $0.id == command.id }).count == 1 else {
              conflicts.append(.init(
                id: "\(configuration.id)/\(group.id)/\(workflow.id)/\(command.id)/\(conflicts.count)",
                location: "\(configuration.name) › \(group.name) › \(workflow.name) › \(command.name)",
                differences: [], change: "Duplicate command ID; this item cannot be matched safely.",
              ))
              continue
            }

            let oldCommand = oldCommands.first
            let differences = oldCommand.map { fieldDifferences($0, command, ignoring: ["migrationReview"]) } ?? []
            guard oldCommand == nil || !differences.isEmpty else { continue }

            conflicts.append(.init(
              id: "\(configuration.id)/\(group.id)/\(workflow.id)/\(command.id)/\(conflicts.count)",
              location: "\(configuration.name) › \(group.name) › \(workflow.name) › \(command.name)",
              differences: differences,
              change: oldCommand == nil ? "Incoming command does not have a matching native command ID." : nil,
            ))
          }
          if let oldWorkflow {
            for command in oldWorkflow.commands where !workflow.commands.contains(where: { $0.id == command.id }) {
              let values = comparisonObject(command, ignoring: ["migrationReview"]) ?? [:]
              let differences = values.keys.sorted().map { key in
                MigrationConflict.FieldDifference(field: key, native: values[key].map(Self.displayValue), incoming: nil)
              }
              conflicts.append(.init(
                id: "\(configuration.id)/\(group.id)/\(workflow.id)/\(command.id)/\(conflicts.count)",
                location: "\(configuration.name) › \(group.name) › \(workflow.name) › \(command.name)",
                differences: differences,
                change: "Native command is absent from the incoming configuration; keep native by default.",
              ))
            }
          }
        }
      }
    }
    return conflicts
  }

  private static func parentDifferences<Parent: Encodable, Child: Identifiable>(
    _ native: Parent, _ incoming: Parent, children: WritableKeyPath<Parent, [Child]>, order: String,
  ) -> [MigrationConflict.FieldDifference] where Child.ID == String {
    // Compare children separately by identity, but retain the order that governs execution and ownership.
    var before = native
    var after = incoming
    let oldIDs = before[keyPath: children].map(\.id)
    let newIDs = after[keyPath: children].map(\.id)
    before[keyPath: children] = []
    after[keyPath: children] = []
    var changes = fieldDifferences(before, after, ignoring: ["name", "symbol", "color"])
    if oldIDs != newIDs {
      changes.append(.init(field: order, native: displayValue(oldIDs), incoming: displayValue(newIDs)))
    }
    return changes
  }

  private static func comparisonObject(_ value: some Encodable, ignoring fields: Set<String>) -> [String: Any]? {
    let encoder = JSONEncoder()
    guard let data = try? encoder.encode(value),
          var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

    for field in fields { object.removeValue(forKey: field) }
    return object
  }

  private static func fieldDifferences<Value: Encodable>(
    _ native: Value, _ incoming: Value, ignoring fields: Set<String>,
  ) -> [MigrationConflict.FieldDifference] {
    guard let old = comparisonObject(native, ignoring: fields),
          let new = comparisonObject(incoming, ignoring: fields) else {
      return [.init(field: "comparison", native: "Unable to compare safely", incoming: "Unable to compare safely")]
    }

    func compare(_ old: [String: Any], _ new: [String: Any], prefix: String) -> [MigrationConflict.FieldDifference] {
      var changes: [MigrationConflict.FieldDifference] = []
      for key in Set(old.keys).union(new.keys).sorted() {
        let field = prefix + key
        if let before = old[key] as? [String: Any], let after = new[key] as? [String: Any] {
          changes += compare(before, after, prefix: field + ".")
          continue
        }
        let before = old[key].map(displayValue)
        let after = new[key].map(displayValue)
        if before != after { changes.append(.init(field: field, native: before, incoming: after)) }
      }
      return changes
    }
    return compare(old, new, prefix: "")
  }

  private static func displayValue(_ value: Any) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
    else {
      return String(describing: value)
    }

    return String(decoding: data, as: UTF8.self)
  }
}
