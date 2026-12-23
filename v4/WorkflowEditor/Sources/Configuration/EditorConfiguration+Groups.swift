import Configuration
import Foundation

extension EditorConfiguration {
  struct GroupNameDraft: Identifiable {
    let id = UUID()
    let snapshot: ConfigurationDocument
    let configurationID: String
    let groupID: String?
    let name: String
    let symbol: String
    let color: String
    let isEnabled: Bool
    let applicationRule: ConfigurationFile.GroupApplicationRule?

    var isRename: Bool { groupID != nil }
  }

  var canAddGroup: Bool { groupEditingSnapshot != nil && selectedConfiguration != nil }
  var canRenameGroup: Bool { canAddGroup && selectedGroup != nil }

  var selectedWorkflowID: String? {
    selectedWorkflowIDs.count == 1 ? selectedWorkflowIDs.first : nil
  }

  func selectWorkflow(_ id: String) {
    guard selectedGroup?.workflows.contains(where: { $0.id == id }) == true else { return }

    selectWorkflows([id])
  }

  func moveWorkflows(_ draft: GroupNameDraft, fromOffsets offsets: IndexSet, toOffset destination: Int) async throws {
    guard let groupID = draft.groupID else { throw ConfigurationWriter.SaveError.groupNotFound }

    try await saveRevision(draft.snapshot, while: { matches(draft) }, update: { file in
      try file.moveWorkflows(
        fromOffsets: offsets, toOffset: destination, groupID: groupID, configurationID: draft.configurationID,
      )
    })
  }

  func addGroupDraft() -> GroupNameDraft? {
    guard let snapshot = groupEditingSnapshot, let configuration = selectedConfiguration else { return nil }

    return GroupNameDraft(
      snapshot: snapshot, configurationID: configuration.id, groupID: nil, name: "",
      symbol: "folder", color: "#5783D0", isEnabled: true, applicationRule: .all,
    )
  }

  func editWorkflows(
    _ ids: Set<String>, in draft: GroupNameDraft, edit: ConfigurationFile.WorkflowSelectionEdit,
  ) async throws {
    guard let groupID = draft.groupID else { throw ConfigurationWriter.SaveError.groupNotFound }

    let selection = selectedWorkflowIDs
    try await saveRevision(draft.snapshot, while: {
      matches(draft) && selectedWorkflowIDs == selection
    }, update: { file in
      try file.editWorkflows(ids, groupID: groupID, configurationID: draft.configurationID, edit: edit)
    })
    switch edit {
    case let .move(destination):
      selectGroup(destination)
      selectWorkflows(ids)
    case .duplicate:
      if let group = selectedGroup { selectWorkflows(Set(group.workflows.suffix(ids.count).map(\.id))) }
    case .setEnabled, .delete: break
    }
  }

  func renameGroupDraft() -> GroupNameDraft? {
    guard let snapshot = groupEditingSnapshot, let configuration = selectedConfiguration,
          let group = selectedGroup else { return nil }

    return GroupNameDraft(
      snapshot: snapshot, configurationID: configuration.id, groupID: group.id, name: group.name,
      symbol: group.symbol, color: group.color, isEnabled: group.isEnabled, applicationRule: group.applicationRule,
    )
  }

  func matches(_ draft: GroupNameDraft) -> Bool {
    selectedConfigurationID == draft.configurationID && groupEditingSnapshot?.source == draft.snapshot.source &&
      (!draft.isRename || selectedGroupID == draft.groupID)
  }

  func saveGroupName(_ draft: GroupNameDraft, name: String) async throws {
    let groupID = draft.groupID ?? UUID().uuidString
    try await saveRevision(draft.snapshot, while: { matches(draft) }, update: { file in
      if draft.isRename {
        try file.renameGroup(groupID, in: draft.configurationID, to: name)
      } else {
        try file.appendGroup(id: groupID, name: name, to: draft.configurationID)
      }
    })
    if !draft.isRename { selectGroup(groupID) }
  }

  func saveGroup(
    _ draft: GroupNameDraft, name: String, icon: (symbol: String, color: String),
    rule: ConfigurationFile.GroupApplicationRule?, isEnabled: Bool,
  ) async throws {
    guard let groupID = draft.groupID else {
      try await saveGroupName(draft, name: name)
      return
    }

    try await saveRevision(draft.snapshot, while: { matches(draft) }, update: { file in
      try file.editGroup(
        groupID, in: draft.configurationID, name: name, icon: icon, rule: rule, isEnabled: isEnabled,
      )
    })
  }
}
