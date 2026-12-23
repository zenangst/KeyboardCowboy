import Foundation

public extension ConfigurationFile {
  internal func groupIndices(_ id: String, in configurationID: String) throws -> (Int, Int) {
    guard let configuration = Self.uniqueIndex(configurationID, in: configurations),
          let group = Self.uniqueIndex(id, in: configurations[configuration].groups)
    else { throw ConfigurationWriter.SaveError.groupNotFound }

    return (configuration, group)
  }

  mutating func moveGroup(_ id: String, in configurationID: String, toOffset offset: Int) throws {
    let (configuration, index) = try groupIndices(id, in: configurationID)
    guard (0 ... configurations[configuration].groups.count).contains(offset) else {
      throw ConfigurationWriter.SaveError.groupNotFound
    }

    let destination = offset > index ? offset - 1 : offset
    guard destination != index else { return }

    let group = configurations[configuration].groups.remove(at: index)
    configurations[configuration].groups.insert(group, at: destination)
  }

  mutating func moveWorkflows(
    fromOffsets offsets: IndexSet, toOffset destination: Int, groupID: String, configurationID: String,
  ) throws {
    let (configuration, group) = try groupIndices(groupID, in: configurationID)
    var workflows = configurations[configuration].groups[group].workflows
    guard let last = offsets.last, workflows.indices.contains(last),
          (0 ... workflows.count).contains(destination),
          Set(workflows.map(\.id)).count == workflows.count, !workflows.contains(where: \.id.isEmpty)
    else { throw ConfigurationWriter.SaveError.workflowNotFound }

    let moving = offsets.map { workflows[$0] }
    let insertion = destination - offsets.count(in: 0 ..< destination)
    for index in offsets.reversed() { workflows.remove(at: index) }
    workflows.insert(contentsOf: moving, at: insertion)
    configurations[configuration].groups[group].workflows = workflows
  }

  enum WorkflowSelectionEdit: Sendable {
    case move(to: String)
    case duplicate
    case setEnabled(Bool)
    case delete
  }

  mutating func editWorkflows(
    _ ids: Set<String>, groupID: String, configurationID: String, edit: WorkflowSelectionEdit,
  ) throws {
    let (configuration, group) = try groupIndices(groupID, in: configurationID)
    let workflows = configurations[configuration].groups[group].workflows.filter { ids.contains($0.id) }
    guard !ids.isEmpty, !ids.contains(""), workflows.count == ids.count, Set(workflows.map(\.id)) == ids else {
      throw ConfigurationWriter.SaveError.workflowNotFound
    }

    switch edit {
    case let .move(destinationID):
      let (_, destination) = try groupIndices(destinationID, in: configurationID)
      guard destination != group else { return }

      let target = configurations[configuration].groups[destination]
      guard !target.workflows.contains(where: { ids.contains($0.id) }) else {
        throw ConfigurationWriter.SaveError.workflowNotFound
      }

      configurations[configuration].groups[group].workflows.removeAll { ids.contains($0.id) }
      configurations[configuration].groups[destination].workflows.append(contentsOf: workflows)
      // Group changes can change scope, enabled state and imported shortcut priority.
      requiresActivationReview = true
    case .duplicate:
      let copies = Dictionary(uniqueKeysWithValues: ids.map { ($0, UUID().uuidString) })
      let counts = workflowIDCounts
      let duplicates = try workflows.map { workflow in
        var copy = try Self.workflowCopy(workflow, ids: copies, counts: counts)
        copy.name += " Copy"
        return copy
      }
      configurations[configuration].groups[group].workflows.append(contentsOf: duplicates)
    case let .setEnabled(enabled):
      for workflow in workflows where workflow.isEnabled != enabled {
        try setWorkflowEnabled(enabled, at: .init(
          configurationID: configurationID, groupID: groupID, workflowID: workflow.id,
        ))
      }
    case .delete:
      var edited = self
      edited.configurations[configuration].groups[group].workflows.removeAll { ids.contains($0.id) }
      let callers = edited.workflowCallers(ofAny: ids)
      guard callers.isEmpty else { throw ConfigurationWriter.SaveError.workflowReferenced(callers) }

      if workflows.contains(where: \.hasExplicitActivation) || !ids.isDisjoint(with: edited.workflowIDCounts.keys) {
        edited.requiresActivationReview = true
      }
      self = edited
    }
  }

  mutating func duplicateGroup(_ id: String, in configurationID: String, withID newID: String) throws {
    let (configuration, index) = try groupIndices(id, in: configurationID)
    let group = configurations[configuration].groups[index]
    guard !newID.isEmpty, !configurations[configuration].groups.contains(where: { $0.id == newID }),
          !group.hasUserModes, group.legacyFields == nil
    else {
      throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication
    }

    let counts = workflowIDCounts
    let ids = Dictionary(group.workflows.map { ($0.id, UUID().uuidString) }, uniquingKeysWith: { first, _ in first })
    let workflows = try group.workflows.map { try Self.workflowCopy($0, ids: ids, counts: counts) }
    configurations[configuration].groups.insert(.init(
      id: newID, name: "\(group.name) Copy", symbol: group.symbol, color: group.color,
      isEnabled: group.isEnabled, workflows: workflows, rule: group.rule, applicationScope: group.applicationScope,
    ), at: index + 1)
  }

  mutating func removeGroup(_ id: String, in configurationID: String) throws {
    let (configuration, index) = try groupIndices(id, in: configurationID)
    var edited = self
    let group = edited.configurations[configuration].groups.remove(at: index)
    if edited.configurations[configuration].preferredImportedKeyboardGroupIDs?.contains(id) == true {
      edited.configurations[configuration].preferredImportedKeyboardGroupIDs?.removeAll { $0 == id }
      edited.requiresActivationReview = true
    }
    let ids = Set(group.workflows.map(\.id))
    let callers = edited.workflowCallers(ofAny: ids)
    guard callers.isEmpty else { throw ConfigurationWriter.SaveError.workflowReferenced(callers) }

    let exposesDuplicate = !ids.isDisjoint(with: edited.workflowIDCounts.keys)
    if group.hasUserModes || group.workflows.contains(where: \.hasExplicitActivation) || exposesDuplicate {
      edited.requiresActivationReview = true
    }
    self = edited
  }

  mutating func appendGroup(id: String, name: String, to configurationID: String) throws {
    guard let configuration = Self.uniqueIndex(configurationID, in: configurations),
          !id.isEmpty, !configurations[configuration].groups.contains(where: { $0.id == id })
    else { throw ConfigurationWriter.SaveError.groupNotFound }
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw ConfigurationWriter.SaveError.invalidGroupName
    }

    configurations[configuration].groups.append(.init(
      id: id, name: name, symbol: "folder", color: "#5783D0", isEnabled: true, workflows: [],
    ))
  }

  mutating func renameGroup(_ groupID: String, in configurationID: String, to name: String) throws {
    let (configuration, group) = try groupIndices(groupID, in: configurationID)
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw ConfigurationWriter.SaveError.invalidGroupName
    }

    configurations[configuration].groups[group].name = name
  }

  mutating func editGroup(
    _ id: String, in configurationID: String, name: String, icon: (symbol: String, color: String),
    rule: GroupApplicationRule?, isEnabled: Bool? = nil,
  ) throws {
    let (configuration, group) = try groupIndices(id, in: configurationID)
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw ConfigurationWriter.SaveError.invalidGroupName
    }

    if let rule, !rule.isValid { throw ConfigurationWriter.SaveError.invalidGroupRule }

    let original = configurations[configuration].groups[group]
    let scopeChanged = rule != nil && rule != original.applicationRule
    configurations[configuration].groups[group].name = name
    configurations[configuration].groups[group].symbol = icon.symbol
    configurations[configuration].groups[group].color = icon.color
    if scopeChanged, let rule {
      if schemaVersion == Self.nativeVersion, original.rule == nil {
        configurations[configuration].groups[group].applicationScope = .init(rule, id: original.applicationScope?.id)
      } else {
        configurations[configuration].groups[group].applicationRule = rule
      }
    }
    let enabled = isEnabled ?? original.isEnabled
    configurations[configuration].groups[group].isEnabled = enabled
    if scopeChanged || enabled != original.isEnabled { requiresActivationReview = true }
  }
}
