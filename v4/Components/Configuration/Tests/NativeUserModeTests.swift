import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let userModeAddress = ConfigurationWriter.WorkflowAddress(
  configurationID: "config",
  groupID: "group",
  workflowID: "workflow",
)

@Test func `native User Mode creation editing and reload preserve metadata`() async throws {
  let original = try userModeSnapshot()
  let created = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setUserMode(at: userModeAddress, commandID: nil, action: .enable, modeID: "work")
  }
  let createdRow = try #require(created.document.file?.workflow(at: userModeAddress).commands.first)
  let originalID = createdRow.id
  #expect(createdRow.editableUserMode?.action == .enable && createdRow.editableUserMode?.modeID == "work")
  #expect(createdRow.legacyPayload == nil)

  var disabled = try #require(created.document.file)
  try disabled.setCommandEnabled(false, commandID: originalID, at: userModeAddress)
  let disabledRow = try #require(try disabled.workflow(at: userModeAddress).commands.first)
  #expect(disabledRow.isEnabled == false)
  guard case let .userMode(action, modeID, metadata) = disabledRow.content else {
    Issue.record("Expected native User Mode content")
    return
  }

  #expect(action == .enable && modeID == "work" && !disabledRow.isEffectivelyEnabled)

  let edited = try await ConfigurationWriter.prepareEdit(in: ConfigurationReader.parse(disabled.encoded())) {
    try $0.setUserMode(at: userModeAddress, commandID: originalID, action: .toggle, modeID: "personal")
  }
  let reloaded = try #require(try ConfigurationReader.parse(edited.document.source).file)
  let row = try #require(try reloaded.workflow(at: userModeAddress).commands.first)
  #expect(row.id == originalID && !row.isEffectivelyEnabled && row.content.commandMetadata == metadata)
  #expect(row.editableUserMode?.action == .toggle && row.editableUserMode?.modeID == "personal")
  #expect(row.legacyPayload == nil)
}

@Test func `native User Mode rejects stale absent duplicate and foreign targets`() throws {
  var file = try #require(userModeSnapshot().file)
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try file.setUserMode(at: userModeAddress, commandID: nil, action: .enable, modeID: "missing")
  }

  file.configurations.append(.init(
    id: "other", name: "Other", groups: [],
    userModes: LegacyJSON(#"[{"id":"private","name":"Private","isEnabled":true}]"#),
  ))
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try file.setUserMode(at: userModeAddress, commandID: nil, action: .enable, modeID: "private")
  }
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try file.setUserMode(at: userModeAddress, commandID: "absent", action: .enable, modeID: "work")
  }

  let row = ConfigurationDocument.CommandRow(
    id: "duplicate", name: "Existing", isEnabled: true, kind: "userMode",
    content: .userMode(.enable, modeID: "work", metadata: .init(id: "duplicate", name: "Existing")),
  )
  try file.editWorkflow(at: userModeAddress) { $0.commands = [row, row] }
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try file.setUserMode(at: userModeAddress, commandID: "duplicate", action: .disable, modeID: "work")
  }
}

@Test func `native mode duplicates keep identity separate and fail closed when their definition disappears`() throws {
  var file = try #require(try userModeSnapshot().file)
  try file.setUserMode(at: userModeAddress, commandID: nil, action: .disable, modeID: "work")
  let first = try #require(try file.workflow(at: userModeAddress).commands.first)
  try file.duplicateCommand(first.id, at: userModeAddress)
  let workflow = try file.workflow(at: userModeAddress)
  let copy = try #require(workflow.commands.last)
  #expect(first.id != copy.id && copy.editableUserMode?.modeID == "work")
  #expect(file.executionSupport(for: workflow).isRunnable)
  file.configurations[0].userModes = .init(#"[{"id":"other","name":"Work","isEnabled":true}]"#)
  #expect(!file.executionSupport(for: workflow).isRunnable)
  #expect(file.userModeOptions(configurationID: "config").map(\.id) == ["other"])
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try file.setUserMode(at: userModeAddress, commandID: copy.id, action: .enable, modeID: "work")
  }
}

@Test func `keyboard only mode restriction survives edits copies and nested calls`() throws {
  var file = try #require(userModeSnapshot().file)
  try file.setUserMode(at: userModeAddress, commandID: nil, action: .toggle, modeID: "work")
  try file.editWorkflow(at: userModeAddress) { $0.preventsManualExecution = true }
  let id = try #require(file.workflow(at: userModeAddress).commands.first?.id)
  try file.setUserMode(at: userModeAddress, commandID: id, action: .disable, modeID: "personal")
  try file.duplicateWorkflow(at: userModeAddress, withID: "copy")
  let meta = Command.Metadata(id: "call", name: "Call")
  file.configurations[0].groups[0].workflows.append(.init(
    id: "caller", name: "Caller", isEnabled: true, commands: [
      .init(id: meta.id, name: meta.name, isEnabled: true, kind: "runWorkflow",
            content: .runWorkflow(.init(workflowID: "copy", meta: meta))),
    ],
  ))
  file.schemaVersion = ConfigurationFile.nativeVersion
  let saved = try #require(ConfigurationReader.parse(file.encoded()).file)
  for workflow in saved.configurations[0].groups[0].workflows {
    #expect(!saved.executionSupport(for: workflow).isRunnable)
    #expect(!workflow.hasOnlyRepeatableCommands)
  }
}

@Test(arguments: [true, false])
func `missing native mode withholds even disabled rows and callers`(_ enabled: Bool) throws {
  var file = try #require(userModeSnapshot().file)
  try file.setUserMode(at: userModeAddress, commandID: nil, action: .disable, modeID: "work")
  let id = try #require(file.workflow(at: userModeAddress).commands.first?.id)
  if !enabled { try file.setCommandEnabled(false, commandID: id, at: userModeAddress) }
  let meta = Command.Metadata(id: "call", name: "Call")
  file.configurations[0].groups[0].workflows.append(.init(
    id: "caller", name: "Caller", isEnabled: true, commands: [
      .init(id: meta.id, name: meta.name, isEnabled: true, kind: "runWorkflow",
            content: .runWorkflow(.init(workflowID: "workflow", meta: meta))),
    ],
  ))
  #expect(file.incompleteMigrationWorkflowIDs.isEmpty)
  file.configurations[0].userModes = .init(#"[{"id":"other","name":"Work","isEnabled":true}]"#)
  file.configurations.append(.init(
    id: "foreign", name: "Foreign", groups: [],
    userModes: .init(#"[{"id":"work","name":"Work","isEnabled":false}]"#),
  ))
  let withheld = file.incompleteMigrationWorkflowIDs
  #expect(withheld == ["workflow", "caller"])
  let modes = try #require(file.legacyUserModeIDs[userModeAddress.configurationID])
  let blockers = file.configurations[0].groups[0].workflows.map {
    $0.blockingCommandIDs(modeIDs: modes, counts: file.workflowIDCounts, withheld: withheld)
  }
  #expect(blockers == [[id], ["call"]])
  file.schemaVersion = ConfigurationFile.nativeVersion
  let bytes = try file.encoded()
  #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(bytes) }
}

@Test func `native User Mode edit requires activation approval and keeps opaque rows`() async throws {
  var original = try #require(userModeSnapshot(assigned: true).file)
  let opaque = ConfigurationDocument.CommandRow(
    id: "opaque", name: "Opaque", isEnabled: true, kind: "future", content: .unsupported,
    legacyPayload: LegacyJSON(#"{"future":true}"#),
  )
  try original.editWorkflow(at: userModeAddress) { $0.commands = [opaque] }
  let edit = try await ConfigurationWriter.prepareEdit(in: ConfigurationReader.parse(original.encoded())) {
    try $0.setUserMode(at: userModeAddress, commandID: nil, action: .disable, modeID: "work")
  }
  let pending = try #require(edit.document.file)
  #expect(pending.requiresActivationReview)
  let opaqueRow = try #require(try pending.workflow(at: userModeAddress).commands.first)
  #expect(opaqueRow.legacyPayload?.source == opaque.legacyPayload?.source)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: edit.document)
  #expect(try approved.document.file?.workflow(at: userModeAddress).commands.last?.editableUserMode?.action == .disable)
}

@Test func `historical typed User Mode rows upgrade without their archive`() async throws {
  let fixture = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../../Scripts/Fixtures/LegacyUserModes.json")
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: fixture)
  var file = try #require(imported.document.file)
  let address = ConfigurationWriter.WorkflowAddress(
    configurationID: "first", groupID: "commands", workflowID: "enable",
  )
  try file.editWorkflow(at: address) { workflow in
    let importedRow = try #require(workflow.commands.first)
    guard case let .userMode(action, modeID, metadata) = importedRow.content else {
      Issue.record("Expected typed native User Mode content")
      return
    }

    workflow.commands[0] = .init(
      id: importedRow.id, name: importedRow.name, isEnabled: importedRow.isEnabled, kind: "builtInCommand",
      content: .legacyUserMode(action, modeID: modeID, metadata: metadata),
      legacyPayload: .init(archivedEnableMode),
    )
  }

  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
  let row = try #require(ConfigurationReader.parse(upgraded).file?.workflow(at: address).commands.first)
  #expect(row.editableUserMode?.action == .enable && row.editableUserMode?.modeID == "shared")
  #expect(row.legacyPayload == nil)
}

@Test func `archived mode previews never authorize lossy conversion or ambiguous membership`() throws {
  let future = LegacyJSON(#"[{"id":"work","name":"Work","isEnabled":true,"future":1}]"#)
  #expect(UserModeDefinition.archived(future)?.first?.id == "work")
  #expect(UserModeDefinition.exact(future) == nil)
  let file = try #require(userModeSnapshot().file)
  var group = file.configurations[0].groups[0]
  for source in [
    future.source,
    #"[{"id":"work","id":"work","name":"Work","isEnabled":true}]"#,
    #"[{"id":"work","name":"Work","isEnabled":1}]"#,
    #"[{"id":"work","name":"A","isEnabled":true},{"id":"work","name":"B","isEnabled":false}]"#,
    #"[{"id":" work","name":"Work","isEnabled":true}]"#,
  ] {
    group.userModes = LegacyJSON(source)
    #expect(UserModeDefinition.exact(group.userModes) == nil)
    #expect(group.hasUserModes && !group.originalKeyboardScope.supported)
    #expect(file.singleLegacyMode(group, configurationID: "config") == nil)
  }
}

@MainActor @Test func `native mode membership preserves scope and never selects by name`() throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  var file = try #require(userModeSnapshot().file)
  file.configurations[0].groups[0].userModes = .init(#"[{"id":"work","name":"Other","isEnabled":false}]"#)
  let published = try file.withholdingIncompleteWorkflows(layout: layout)
  var saved = try #require(ConfigurationReader.parse(published.encoded()).file)
  let config = saved.configurations[0]
  let group = config.groups[0]
  #expect(config.userModes == nil && config.hasUserModes && group.userModes == nil && group.hasUserModes)
  #expect(config.modeDefinitions?.map(\.isEnabled) == [true, false])
  #expect(group.modeMemberships?.first?.isEnabled == false && !group.originalKeyboardScope.supported)
  #expect(saved.singleLegacyMode(group, configurationID: config.id) == "work")
  #expect(saved.userModeOptions(configurationID: config.id).map(\.name) == ["Work", "Personal"])
  saved.configurations[0].modeDefinitions = [.init(id: "foreign", name: "Other", isEnabled: true)]
  #expect(saved.singleLegacyMode(group, configurationID: config.id) == nil)
  saved.configurations[0].groups[0].userModes = .init("[]")
  #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(saved.encoded()) }
  saved = published
  saved.schemaVersion = 1
  #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(saved.encoded()) }
}

private func userModeSnapshot(assigned: Bool = false) throws -> ConfigurationDocument {
  var workflow = ConfigurationDocument.Workflow(id: "workflow", name: "Workflow", isEnabled: true, commands: [])
  if assigned { workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.control]) }
  let group = ConfigurationDocument.Group(
    id: "group", name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
  )
  let configuration = ConfigurationDocument.Configuration(
    id: "config", name: "Config", groups: [group],
    userModes: LegacyJSON(
      #"[{"id":"work","name":"Work","isEnabled":true},{"id":"personal","name":"Personal","isEnabled":false}]"#,
    ),
  )
  var file = ConfigurationFile(configurations: [configuration])
  file.requiresActivationReview = false
  return try ConfigurationReader.parse(file.encoded())
}
