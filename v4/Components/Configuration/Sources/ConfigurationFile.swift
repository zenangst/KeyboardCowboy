import ApplicationCatalog
import Commands
import Foundation
import KeyCodeSystem

/// The v4-owned, editable on-disk model.
public struct ConfigurationFile: Codable, Sendable {
  public static let currentVersion = 1
  static let nativeVersion = 2

  public enum CommandMoveDirection: Sendable {
    case up
    case down
  }

  public internal(set) var schemaVersion: Int
  public var configurations: [ConfigurationDocument.Configuration]
  public var requiresActivationReview: Bool
  /// The old remap file stays intact; its activator now belongs to workflow groups.
  public private(set) var migratedLayerSource: UInt16?

  public mutating func importHeldKeyBindings(
    source: UInt16,
    bindings: [(input: UInt16, output: UInt16)],
    enabled: Bool,
    in destination: (configurationID: String, groupID: String),
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) throws {
    let (configurationID, groupID) = destination
    guard migratedLayerSource == nil, !bindings.isEmpty,
          let configuration = Self.uniqueIndex(configurationID, in: configurations),
          let group = Self.uniqueIndex(groupID, in: configurations[configuration].groups)
    else { throw ConfigurationWriter.SaveError.unsupportedKeyboardSequence }

    var edited = self
    var remaining = bindings
    var disabled: [ConfigurationWriter.WorkflowAddress] = []
    let archived = originalHeldRoutes(configuration, layout: layout)
    for group in configurations[configuration].groups {
      for workflow in group.workflows {
        guard let sequence = try Self.importedSequence(workflow, route: archived[workflow.id], source: source)
        else { continue }

        let address = ConfigurationWriter.WorkflowAddress(
          configurationID: configurationID, groupID: group.id, workflowID: workflow.id,
        )
        if let index = remaining.firstIndex(where: { $0.input == sequence.chords[1].keyCode }) {
          let binding = remaining.remove(at: index)
          try edited.replaceHeldOutput(binding.output, at: address, workflow: workflow)
          try edited.setKeyboardSequence(
            at: address,
            sequence: .init(chords: sequence.chords, heldLeader: true, allowRepeat: true),
          )
          if !enabled { disabled.append(address) }
        } else {
          try edited.setKeyboardSequence(at: address, sequence: sequence)
        }
      }
    }
    for binding in remaining {
      let id = UUID().uuidString
      let address = ConfigurationWriter.WorkflowAddress(
        configurationID: configurationID,
        groupID: groupID,
        workflowID: id,
      )
      edited.configurations[configuration].groups[group].workflows.append(.init(
        id: id, name: "Key \(source) + \(binding.input) → \(binding.output)", isEnabled: true, commands: [],
      ))
      try edited.setSentKeystrokes(at: address, commandID: nil, keys: [.init(keyCode: binding.output)])
      try edited.setKeyboardSequence(at: address, sequence: .init(chords: [
        .init(keyCode: source, modifiers: []), .init(keyCode: binding.input, modifiers: []),
      ], heldLeader: true, allowRepeat: true), layout: layout)
      if !enabled { disabled.append(address) }
    }
    for address in disabled { try edited.setWorkflowEnabled(false, at: address) }
    edited.migratedLayerSource = source
    edited.requiresActivationReview = true
    self = edited
  }

  func originalHeldRoutes(
    _ configuration: Int, layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) -> [String: ImportedKeyboardRoute] {
    // Reconstruct the original family even when a newer importer has installed its held triggers.
    var original = self
    for g in original.configurations[configuration].groups.indices {
      for w in original.configurations[configuration].groups[g].workflows.indices {
        let workflow = original.configurations[configuration].groups[g].workflows[w]
        if workflow.keyboardSequenceActivation?.heldLeader == true, workflow.legacyLeaderDelay != nil {
          original.configurations[configuration].groups[g].workflows[w].keyboardSequenceActivation = nil
        }
      }
    }
    return original.legacyKeyboardRoutes(layout: layout, requireMarker: false, heldOnly: true)
  }

  private static func importedSequence(
    _ workflow: ConfigurationDocument.Workflow, route: ImportedKeyboardRoute?, source: UInt16,
  ) throws -> ConfigurationDocument.Workflow.KeyboardSequenceActivation? {
    if let marker = workflow.reviewedQuoteLayerTap, marker.keys.first?.code == source, marker != route {
      throw ConfigurationWriter.SaveError.keyboardShortcutConflict
    }
    guard let route, route.keys.first?.code == source, let delay = workflow.legacyLeaderDelay else { return nil }

    let sequence = Self.heldSequence(route, delay: delay)
    if let existing = workflow.keyboardSequenceActivation {
      guard existing.heldLeader == true, existing.minimumHoldMilliseconds == delay, existing.allowRepeat != true,
            existing.bundleIdentifier == nil, existing.chords.allSatisfy(\.modifiers.isEmpty),
            existing.chords.map(\.keyCode) == sequence.chords.map(\.keyCode)
      else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }
    }
    return sequence
  }

  private mutating func replaceHeldOutput(
    _ output: UInt16, at address: ConfigurationWriter.WorkflowAddress, workflow: ConfigurationDocument.Workflow,
  ) throws {
    guard workflow.commands.count == 1, let row = workflow.commands.first,
          case let .keyboardSequence(previous) = row.content,
          row.isEffectivelyEnabled, row.legacyPayload != nil || row.isNativeKeyboardOutput
    else {
      throw ConfigurationWriter.SaveError.keyboardShortcutConflict
    }

    let command = Command.KeyboardSequence(keys: [.init(keyCode: output)], meta: previous.meta)
    guard command.isValid else { throw ConfigurationWriter.SaveError.invalidSentKeystrokes }

    try editWorkflow(at: address) {
      $0.commands[0] = .init(
        id: row.id,
        name: row.name,
        isEnabled: row.isEnabled,
        kind: "keyboardSequence",
        content: .keyboardSequence(command),
        legacyPayload: row.legacyPayload,
      )
    }
  }

  public init(configurations: [ConfigurationDocument.Configuration], requiresActivationReview: Bool = true) {
    schemaVersion = Self.currentVersion
    self.configurations = configurations
    self.requiresActivationReview = requiresActivationReview
  }

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(self)
  }

  public mutating func editWorkflow(
    at address: ConfigurationWriter.WorkflowAddress,
    _ edit: (inout ConfigurationDocument.Workflow) throws -> Void,
  ) throws {
    let indices = try workflowIndices(at: address)
    var candidate = configurations[indices.configuration].groups[indices.group].workflows[indices.workflow]
    let originalName = candidate.name
    try edit(&candidate)
    let updatedName = candidate.name
    if updatedName != originalName, updatedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      throw ConfigurationWriter.SaveError.invalidName
    }
    let original = configurations[indices.configuration].groups[indices.group].workflows[indices.workflow]
    let conflicts = original.commands.filter(\.hasConflictingIdentity)
    let updatedConflicts = candidate.commands.filter(\.hasConflictingIdentity)
    if !conflicts.isEmpty || !updatedConflicts.isEmpty {
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      guard try encoder.encode(conflicts) == encoder.encode(updatedConflicts) else {
        throw ConfigurationWriter.SaveError.commandNotFound
      }
    }
    configurations[indices.configuration].groups[indices.group].workflows[indices.workflow] = candidate
  }

  public func workflow(at address: ConfigurationWriter.WorkflowAddress) throws -> ConfigurationDocument.Workflow {
    let indices = try workflowIndices(at: address)
    return configurations[indices.configuration].groups[indices.group].workflows[indices.workflow]
  }

  private struct WorkflowIndices {
    let configuration: Int
    let group: Int
    let workflow: Int
  }

  private func workflowIndices(at address: ConfigurationWriter.WorkflowAddress) throws -> WorkflowIndices {
    guard let configuration = Self.uniqueIndex(address.configurationID, in: configurations),
          let group = Self.uniqueIndex(address.groupID, in: configurations[configuration].groups),
          let workflow = Self.uniqueIndex(address.workflowID, in: configurations[configuration].groups[group].workflows)
    else { throw ConfigurationWriter.SaveError.workflowNotFound }

    return .init(configuration: configuration, group: group, workflow: workflow)
  }

  public mutating func duplicateWorkflow(at address: ConfigurationWriter.WorkflowAddress, withID id: String) throws {
    let indices = try workflowIndices(at: address)
    let source = configurations[indices.configuration].groups[indices.group].workflows[indices.workflow]
    var copy = try Self.workflowCopy(source, ids: [source.id: id], counts: workflowIDCounts)
    copy.name += " Copy"
    configurations[indices.configuration].groups[indices.group].workflows.append(copy)
  }

  static func workflowCopy(
    _ source: ConfigurationDocument.Workflow, ids: [String: String], counts: [String: Int],
  ) throws -> ConfigurationDocument.Workflow {
    guard !source.id.isEmpty, counts[source.id] == 1 else { throw ConfigurationWriter.SaveError.workflowNotFound }
    guard let id = ids[source.id], !id.isEmpty, counts[id] == nil, source.metadata == nil, source.legacyFields == nil,
          !source.commands.contains(where: \.hasConflictingIdentity)
    else {
      throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication
    }

    let commands = try source.commands.map { try $0.duplicate(from: source.id, workflowIDs: ids) }
    return .init(
      id: id, name: source.name, isEnabled: source.isEnabled, commands: commands,
      preventsManualExecution: source.preventsManualExecution, execution: source.execution,
    )
  }

  public mutating func setWorkflowEnabled(_ isEnabled: Bool, at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    guard workflow.isEnabled != isEnabled else { return }

    if isEnabled, workflow.commands.contains(where: \.requiresDisabledWorkflow) {
      throw ConfigurationWriter.SaveError.unsupportedSource
    }

    try editWorkflow(at: address) { $0.isEnabled = isEnabled }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  public func workflowCallers(of workflowID: String) -> [String] {
    workflowCallers(ofAny: [workflowID])
  }

  func workflowCallers(ofAny ids: Set<String>) -> [String] {
    var callers: [String] = []
    for configuration in configurations {
      for group in configuration.groups {
        for workflow in group.workflows where workflow.commands.contains(where: { row in
          guard case let .runWorkflow(call) = row.content else { return false }

          return ids.contains(call.workflowID)
        }) {
          callers.append("\(configuration.name) › \(group.name) › \(workflow.name) (\(workflow.id))")
        }
      }
    }
    return callers
  }

  public mutating func removeWorkflow(at address: ConfigurationWriter.WorkflowAddress) throws {
    let indices = try workflowIndices(at: address)
    let callers = workflowCallers(of: address.workflowID)
    guard callers.isEmpty else { throw ConfigurationWriter.SaveError.workflowReferenced(callers) }

    let removed = configurations[indices.configuration].groups[indices.group].workflows.remove(at: indices.workflow)
    // Removing a route or a duplicate ID can expose another workflow.
    if removed.hasExplicitActivation || configurations.flatMap(\.groups).flatMap(\.workflows).contains(where: {
      $0.id == removed.id
    }) {
      requiresActivationReview = true
    }
  }

  mutating func appendWorkflow(
    _ workflow: ConfigurationDocument.Workflow, at address: ConfigurationWriter.WorkflowAddress,
    createConfiguration: Bool, createGroup: Bool,
  ) throws {
    if createConfiguration, configurations.isEmpty {
      configurations.append(.init(id: address.configurationID, name: "Default Configuration", groups: []))
    }
    guard let configuration = Self.uniqueIndex(address.configurationID, in: configurations) else {
      throw ConfigurationWriter.SaveError.groupNotFound
    }

    if createGroup, configurations[configuration].groups.isEmpty {
      try appendGroup(id: address.groupID, name: "Workflows", to: address.configurationID)
    }
    guard let group = Self.uniqueIndex(address.groupID, in: configurations[configuration].groups) else {
      throw ConfigurationWriter.SaveError.groupNotFound
    }

    configurations[configuration].groups[group].workflows.append(workflow)
  }

  static func uniqueIndex<T: Identifiable>(_ id: String, in values: [T]) -> Int? where T.ID == String {
    let matches = values.indices.filter { values[$0].id == id }
    return matches.count == 1 ? matches.first : nil
  }
}
