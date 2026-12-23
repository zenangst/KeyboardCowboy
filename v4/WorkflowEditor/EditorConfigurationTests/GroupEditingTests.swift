import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

private let sourceJSON = #"""
{
  "schemaVersion": 1,
  "requiresActivationReview": false,
  "configurations": [
    {"id":"other","name":"Other","groups":[]},
    {"id":"config","name":"Config","legacyFields":{"future":"[1,2]"},"groups":[
      {"id":"group","name":"Original","symbol":"star","color":"#123456","isEnabled":false,
       "rule":"{\"opaque\":123456789012345678901234567890}","userModes":"[]","legacyFields":{"future":"true"},
       "workflows":[{"id":"workflow","name":"Workflow","isEnabled":true,"commands":[
         {"id":"command","name":"Unknown","content":{"unsupported":{}},"legacyPayload":"{\"unknown\":[1,2]}"}
       ]}]},
      {"id":"sibling","name":"Sibling","symbol":"folder","color":"#000","isEnabled":true,"workflows":[]}
    ]}
  ]
}
"""#
private let source = Data(sourceJSON.utf8)

private let renamedSource = Data(sourceJSON
  .replacingOccurrences(of: #""Original""#, with: #""Renamed""#)
  .utf8)

@Test @MainActor func `multiple workflows move in order without enabling single workflow actions`() async throws {
  try await withGroupEditor(source) { editor, location in
    editor.selectConfiguration("config")
    for _ in 0 ..< 3 { try await editor.addNextWindowWorkflow() }
    let ids = try #require(editor.selectedGroup?.workflows.map(\.id))
    try #require(ids.count == 4)
    let selected: Set = [ids[0], ids[2]]
    editor.selectWorkflows(selected)
    #expect(editor.selectedWorkflow == nil)
    #expect(editor.workflowAddress == nil)
    #expect(editor.renameDraft() == nil)
    let draft = try #require(editor.renameGroupDraft())
    try await editor.moveWorkflows(draft, fromOffsets: IndexSet([0, 2]), toOffset: 4)
    let saved = try ConfigurationReader.load(from: location.url)
    let workflows = saved.configurations[1].groups[0].workflows
    #expect(workflows.map(\.id) == [ids[1], ids[3], ids[0], ids[2]])
    #expect(editor.selectedWorkflowIDs == selected)
    #expect(workflows[2].commands.first?.legacyPayload?.source == #"{"unknown":[1,2]}"#)
    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await editor.moveWorkflows(draft, fromOffsets: IndexSet(integer: 0), toOffset: 4)
    }
    editor.selectWorkflow(ids[2])
    #expect(editor.selectedWorkflowID == ids[2])
    editor.selectGroup("sibling")
    #expect(editor.selectedWorkflowIDs.isEmpty)
  }
}

@Test @MainActor func `workflow menu follows copies and moves and rejects a stale delete`() async throws {
  try await withGroupEditor(source) { editor, location in
    editor.selectConfiguration("config")
    for _ in 0 ..< 2 { try await editor.addNextWindowWorkflow() }
    let group = try #require(editor.selectedGroup)
    let originals = Set(group.workflows.suffix(2).map(\.id))
    editor.selectWorkflows(originals)
    let draft = try #require(editor.renameGroupDraft())
    try await editor.editWorkflows(originals, in: draft, edit: .duplicate)
    let copies = editor.selectedWorkflowIDs
    #expect(copies.count == 2)
    #expect(copies.isDisjoint(with: originals))
    let move = try #require(editor.renameGroupDraft())
    try await editor.editWorkflows(copies, in: move, edit: .move(to: "sibling"))
    #expect(editor.selectedGroupID == "sibling")
    #expect(editor.selectedWorkflowIDs == copies)
    let disable = try #require(editor.renameGroupDraft())
    try await editor.editWorkflows(copies, in: disable, edit: .setEnabled(false))
    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await editor.editWorkflows(copies, in: disable, edit: .delete)
    }
    let saved = try ConfigurationReader.load(from: location.url)
    #expect(saved.configurations[1].groups[1].workflows.map(\.isEnabled) == [false, false])
    let delete = try #require(editor.renameGroupDraft())
    try await editor.editWorkflows(copies, in: delete, edit: .delete)
    #expect(editor.selectedWorkflowIDs.isEmpty)
    #expect(editor.selectedGroup?.workflows.isEmpty == true)
  }
}

@Test @MainActor func `group editor saves appearance and scope in one revision and rejects stale edits`() async throws {
  try await withGroupEditor(source) { editor, location in
    editor.selectConfiguration("config")
    editor.selectGroup("sibling")
    let draft = try #require(editor.renameGroupDraft())
    try await editor.saveGroup(
      draft, name: "Writing", icon: ("pencil.tip", "#123456"), rule: .allow(["dev.app"]), isEnabled: true,
    )
    let saved = try ConfigurationReader.load(from: location.url)
    let group = saved.configurations[1].groups[1]
    #expect(group.id == "sibling" && group.name == "Writing")
    #expect(group.symbol == "pencil.tip" && group.color == "#123456")
    #expect(group.applicationRule == .allow(["dev.app"]))
    #expect(saved.file?.requiresActivationReview == true)
    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await editor.saveGroup(draft, name: "Old", icon: ("star", "#000"), rule: .all, isEnabled: false)
    }
    #expect(try ConfigurationReader.read(from: location.url) == saved.source)
  }
}

@Test @MainActor func `group toggle preserves workflow enablement and requires activation review`() async throws {
  try await withGroupEditor(source) { editor, location in
    editor.selectConfiguration("config")
    editor.selectGroup("group")
    for enabled in [true, false] {
      let draft = try #require(editor.renameGroupDraft())
      #expect(draft.isEnabled != enabled)
      try await editor.saveGroup(
        draft, name: draft.name, icon: (draft.symbol, draft.color), rule: draft.applicationRule, isEnabled: enabled,
      )
      let saved = try ConfigurationReader.load(from: location.url)
      let group = saved.configurations[1].groups[0]
      #expect(group.isEnabled == enabled && editor.selectedGroup?.isEnabled == enabled)
      #expect(group.workflows.first?.isEnabled == true)
      #expect(group.applicationRule == nil)
      #expect(saved.file?.requiresActivationReview == true)
    }
  }
}

@Test @MainActor func `group saves preserve identifiers selection and opaque data`() async throws {
  try await withGroupEditor(source) { editor, location in
    editor.selectConfiguration("config")
    editor.selectWorkflow("workflow")
    let rename = try #require(editor.renameGroupDraft())
    await #expect(throws: ConfigurationWriter.SaveError.invalidGroupName) {
      try await editor.saveGroupName(rename, name: " \n")
    }
    #expect(try ConfigurationReader.read(from: location.url) == source)

    try await editor.saveGroupName(rename, name: "Renamed")
    #expect(editor.selectedGroupID == "group")
    #expect(editor.selectedWorkflowID == "workflow")
    let renamed = try ConfigurationReader.load(from: location.url)
    #expect(try json(renamed.source).isEqual(json(renamedSource)))

    let addition = try #require(editor.addGroupDraft())
    try await editor.saveGroupName(addition, name: "New Group")
    let id = try #require(editor.selectedGroupID)
    #expect(UUID(uuidString: id) != nil)
    #expect(editor.selectedWorkflowID == nil)
    #expect(editor.selectedGroup?.workflows.isEmpty == true)
    var saved = try #require(ConfigurationReader.load(from: location.url).file)
    #expect(saved.configurations.map(\.id) == ["other", "config"])
    #expect(saved.configurations[1].groups.map(\.id) == ["group", "sibling", id])
    let added = saved.configurations[1].groups.removeLast()
    #expect(added.name == "New Group")
    #expect(added.isEnabled)
    #expect(added.workflows.isEmpty)
    #expect(try json(JSONEncoder().encode(saved)).isEqual(json(renamedSource)))
  }
}

@Test(arguments: [false, true])
@MainActor func `group saves reject stale revisions`(isRename: Bool) async throws {
  try await withGroupEditor(source) { editor, location in
    editor.selectConfiguration("config")
    let draft = try #require(isRename ? editor.renameGroupDraft() : editor.addGroupDraft())
    try renamedSource.write(to: location.url, options: .atomic)

    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await editor.saveGroupName(draft, name: "Stale")
    }
    #expect(try ConfigurationReader.read(from: location.url) == renamedSource)
    #expect(editor.selectedGroupID == "group")
  }
}

@Test(arguments: [false, true])
@MainActor func `group actions require an editable owned snapshot`(isOverride: Bool) async throws {
  let unsupported = Data(sourceJSON
    .replacingOccurrences(of: #""schemaVersion": 1"#, with: #""schemaVersion": 1, "unknown": true"#)
    .utf8)
  let bytes = isOverride ? source : unsupported
  try await withGroupEditor(bytes, isOverride: isOverride) { editor, location in
    editor.selectConfiguration("config")
    #expect(editor.selectedGroup?.id == "group")
    #expect(!editor.canAddGroup && !editor.canRenameGroup)
    #expect(editor.addGroupDraft() == nil && editor.renameGroupDraft() == nil)
    let saved = try ConfigurationReader.read(from: location.url)
    #expect(saved == bytes)
  }
}

@Test @MainActor func `group actions require an existing configuration`() async throws {
  let empty = try JSONEncoder().encode(ConfigurationFile(configurations: []))
  try await withGroupEditor(empty) { editor, _ in
    #expect(!editor.canAddGroup && !editor.canRenameGroup)
    #expect(editor.addGroupDraft() == nil && editor.renameGroupDraft() == nil)
  }
}

@Test @MainActor func `group drafts stay bound to the original configuration`() async throws {
  try await withGroupEditor(source) { editor, location in
    #expect(editor.selectedConfigurationID == "other")
    #expect(editor.selectedGroupID == nil)
    let draft = try #require(editor.addGroupDraft())
    editor.selectConfiguration("config")

    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await editor.saveGroupName(draft, name: "First group")
    }
    #expect(try ConfigurationReader.read(from: location.url) == source)

    editor.selectConfiguration("other")
    try await editor.saveGroupName(draft, name: "First group")
    let saved = try ConfigurationReader.load(from: location.url)
    #expect(saved.configurations.first?.groups.map(\.name) == ["First group"])
    #expect(editor.selectedGroupID == saved.configurations.first?.groups.first?.id)
  }
}

@MainActor private func withGroupEditor(
  _ bytes: Data, isOverride: Bool = false,
  _ check: (EditorConfiguration, ConfigurationLocation) async throws -> Void,
) async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let owned = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try owned.prepareForObservation()
  defer { try? FileManager.default.removeItem(at: home) }
  let location = isOverride
    ? try ConfigurationLocation.resolve(in: ["--configuration", owned.url.path], homeDirectory: home)
    : owned
  try bytes.write(to: location.url)
  let editor = EditorConfiguration()
  let observer = Task { await editor.watchConfiguration(at: location) }
  defer { observer.cancel() }

  let deadline = ContinuousClock.now + .seconds(3)
  while editor.document?.source != bytes, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(editor.document?.source == bytes)
  try await check(editor, location)
  observer.cancel()
  await observer.value
}

private func json(_ data: Data) throws -> NSDictionary {
  try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
}
