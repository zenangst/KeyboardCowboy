import CryptoKit
import Foundation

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
    return try LegacyImport(
      document: ConfigurationReader.parse(file.encoded()), sourceURL: draft.sourceURL,
      originalSource: draft.originalSource,
    )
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
    incoming: ConfigurationDocument,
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
      appendConfigurationConflicts(
        configuration, native: native, incoming: incoming, to: &conflicts,
      )
    }
    return conflicts
  }

  private static func appendConfigurationConflicts(
    _ configuration: ConfigurationDocument.Configuration,
    native: ConfigurationDocument,
    incoming: ConfigurationDocument,
    to conflicts: inout [MigrationConflict],
  ) {
    let oldConfigurations = native.configurations.filter { $0.id == configuration.id }
    let duplicate = oldConfigurations.count > 1
      || incoming.configurations.filter { $0.id == configuration.id }.count > 1
    guard !duplicate, let oldConfiguration = oldConfigurations.first else {
      conflicts.append(.init(
        id: "\(configuration.id)/\(conflicts.count)", location: configuration.name, differences: [],
        change: duplicate ? "Duplicate configuration ID; this item cannot be matched safely." : "New configuration",
      ))
      return
    }

    let changes = parentDifferences(oldConfiguration, configuration, children: \.groups, order: "groupOrder")
    if !changes.isEmpty {
      conflicts.append(.init(
        id: "\(configuration.id)/\(conflicts.count)", location: configuration.name,
        differences: changes, change: "Configuration changes may affect mode or shortcut ownership.",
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
      appendGroupConflicts(group, configuration: configuration, oldConfiguration: oldConfiguration, to: &conflicts)
    }
  }

  private static func appendGroupConflicts(
    _ group: ConfigurationDocument.Group,
    configuration: ConfigurationDocument.Configuration,
    oldConfiguration: ConfigurationDocument.Configuration,
    to conflicts: inout [MigrationConflict],
  ) {
    let oldGroups = oldConfiguration.groups.filter { $0.id == group.id }
    let duplicate = oldGroups.count > 1 || configuration.groups.filter { $0.id == group.id }.count > 1
    guard !duplicate, let oldGroup = oldGroups.first else {
      conflicts.append(.init(
        id: "\(configuration.id)/\(group.id)/\(conflicts.count)",
        location: "\(configuration.name) › \(group.name)", differences: [],
        change: duplicate ? "Duplicate group ID; this item cannot be matched safely." : "New group",
      ))
      return
    }

    let location = "\(configuration.name) › \(group.name)"
    let changes = parentDifferences(oldGroup, group, children: \.workflows, order: "workflowOrder")
    if !changes.isEmpty {
      conflicts.append(.init(
        id: "\(configuration.id)/\(group.id)/\(conflicts.count)", location: location,
        differences: changes, change: "Group changes may affect when its workflows run.",
      ))
    }
    for missing in oldGroup.workflows where !group.workflows.contains(where: { $0.id == missing.id }) {
      conflicts.append(.init(
        id: "\(configuration.id)/\(group.id)/\(missing.id)/\(conflicts.count)",
        location: "\(location) › \(missing.name)",
        differences: [], change: "Workflow absent from incoming group; keep native by default.",
      ))
    }
    for workflow in group.workflows {
      appendWorkflowConflicts(
        workflow, configuration: configuration, group: group, oldGroup: oldGroup, to: &conflicts,
      )
    }
  }

  private static func appendWorkflowConflicts(
    _ workflow: ConfigurationDocument.Workflow,
    configuration: ConfigurationDocument.Configuration,
    group: ConfigurationDocument.Group,
    oldGroup: ConfigurationDocument.Group,
    to conflicts: inout [MigrationConflict],
  ) {
    let oldWorkflows = oldGroup.workflows.filter { $0.id == workflow.id }
    guard oldWorkflows.count <= 1, group.workflows.filter({ $0.id == workflow.id }).count == 1 else {
      conflicts.append(.init(
        id: "\(configuration.id)/\(group.id)/\(workflow.id)/\(conflicts.count)",
        location: "\(configuration.name) › \(group.name) › \(workflow.name)",
        differences: [], change: "Duplicate workflow ID; this item cannot be matched safely.",
      ))
      return
    }

    let oldWorkflow = oldWorkflows.first
    let changes = oldWorkflow.map {
      parentDifferences($0, workflow, children: \.commands, order: "commandOrder",
                        ignoring: ["requiresTriggerForRun", "manualInvocationReviewDigest"])
    } ?? []
    if oldWorkflow == nil || !changes.isEmpty {
      conflicts.append(.init(
        id: "\(configuration.id)/\(group.id)/\(workflow.id)/\(conflicts.count)",
        location: "\(configuration.name) › \(group.name) › \(workflow.name)", differences: changes,
        change: oldWorkflow == nil ? "New workflow" : "Workflow changes may affect when or how it runs.",
      ))
    }
    for command in workflow.commands {
      appendCommandConflicts(
        command, path: (
          id: "\(configuration.id)/\(group.id)/\(workflow.id)",
          location: "\(configuration.name) › \(group.name) › \(workflow.name)",
        ),
        commands: workflow.commands,
        oldCommands: oldWorkflow?.commands ?? [],
        to: &conflicts,
      )
    }
    if let oldWorkflow {
      appendMissingCommandConflicts(
        oldWorkflow, configuration: configuration, group: group, workflow: workflow, to: &conflicts,
      )
    }
  }

  private static func appendCommandConflicts(
    _ command: ConfigurationDocument.CommandRow,
    path: (id: String, location: String),
    commands: [ConfigurationDocument.CommandRow],
    oldCommands: [ConfigurationDocument.CommandRow],
    to conflicts: inout [MigrationConflict],
  ) {
    let matches = oldCommands.filter { $0.id == command.id }
    guard matches.count <= 1, commands.filter({ $0.id == command.id }).count == 1 else {
      conflicts.append(.init(
        id: "\(path.id)/\(command.id)/\(conflicts.count)",
        location: "\(path.location) › \(command.name)",
        differences: [], change: "Duplicate command ID; this item cannot be matched safely.",
      ))
      return
    }

    let oldCommand = matches.first
    let differences = oldCommand.map { fieldDifferences($0, command, ignoring: ["migrationReview"]) } ?? []
    guard oldCommand == nil || !differences.isEmpty else { return }

    conflicts.append(.init(
      id: "\(path.id)/\(command.id)/\(conflicts.count)",
      location: "\(path.location) › \(command.name)",
      differences: differences,
      change: oldCommand == nil ? "Incoming command does not have a matching native command ID." : nil,
    ))
  }

  private static func appendMissingCommandConflicts(
    _ oldWorkflow: ConfigurationDocument.Workflow,
    configuration: ConfigurationDocument.Configuration,
    group: ConfigurationDocument.Group,
    workflow: ConfigurationDocument.Workflow,
    to conflicts: inout [MigrationConflict],
  ) {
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

  private static func parentDifferences<Parent: Encodable, Child: Identifiable>(
    _ native: Parent, _ incoming: Parent, children: WritableKeyPath<Parent, [Child]>, order: String,
    ignoring fields: Set<String> = [],
  ) -> [MigrationConflict.FieldDifference] where Child.ID == String {
    // Compare children separately by identity, but retain the order that governs execution and ownership.
    var before = native
    var after = incoming
    let oldIDs = before[keyPath: children].map(\.id)
    let newIDs = after[keyPath: children].map(\.id)
    before[keyPath: children] = []
    after[keyPath: children] = []
    var changes = fieldDifferences(before, after, ignoring: fields.union(["name", "symbol", "color"]))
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
          let new = comparisonObject(incoming, ignoring: fields)
    else {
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

    return String(data: data, encoding: .utf8) ?? String(describing: value)
  }
}
