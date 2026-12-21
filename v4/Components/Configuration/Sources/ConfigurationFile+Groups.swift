import Foundation

public extension ConfigurationFile {
  private func groupIndices(_ id: String, in configurationID: String) throws -> (Int, Int) {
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

  mutating func duplicateGroup(_ id: String, in configurationID: String, withID newID: String) throws {
    let (configuration, index) = try groupIndices(id, in: configurationID)
    let group = configurations[configuration].groups[index]
    guard !newID.isEmpty, !configurations[configuration].groups.contains(where: { $0.id == newID }),
          group.userModes == nil, group.legacyFields == nil
    else {
      throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication
    }

    let counts = workflowIDCounts
    let ids = Dictionary(group.workflows.map { ($0.id, UUID().uuidString) }, uniquingKeysWith: { first, _ in first })
    let workflows = try group.workflows.map { try Self.workflowCopy($0, ids: ids, counts: counts) }
    configurations[configuration].groups.insert(.init(
      id: newID, name: "\(group.name) Copy", symbol: group.symbol, color: group.color,
      isEnabled: group.isEnabled, workflows: workflows, rule: group.rule,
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
    if group.userModes != nil || group.workflows.contains(where: \.hasExplicitActivation) || exposesDuplicate {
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
}
