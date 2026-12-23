import Commands
@testable import Configuration
import Foundation
import Testing

private let fixtures = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .appending(path: "Scripts/Fixtures")

@Test func `migration flags disabled unresolved siblings and transitive callers without changing the file`() throws {
  typealias Row = ConfigurationDocument.CommandRow
  func workflow(_ id: String, _ targets: String...) -> ConfigurationDocument.Workflow {
    let calls = targets.enumerated().map { index, target in
      let meta = Command.Metadata(id: "\(id)-\(index)", name: "Call")
      return Row(id: meta.id, name: "Call", isEnabled: true, kind: "runWorkflow",
                 content: .runWorkflow(.init(workflowID: target, meta: meta)))
    }
    return .init(id: id, name: id, isEnabled: true, commands: calls)
  }
  var partial = workflow("partial", "leaf")
  var repeated = workflow("repeated", "leaf")
  repeated.commands += repeated.commands
  partial.commands.append(.init(id: "disabled", name: "Unknown", isEnabled: false, kind: nil, content: .unsupported))
  let group = ConfigurationDocument.Group(
    id: "group", name: "Group", symbol: "folder", color: "#000", isEnabled: true,
    workflows: [
      workflow("root", "parent"), workflow("parent", "partial"), partial, workflow("missing", "absent"),
      workflow("a", "b"), workflow("b", "a"), workflow("duplicate"), workflow("duplicate"),
      workflow("ambiguous", "duplicate"), workflow("complete", "leaf", "leaf"), workflow("leaf"), repeated,
    ],
  )
  let file = ConfigurationFile(configurations: [.init(id: "configuration", name: "Configuration", groups: [group])])
  let original = try file.encoded()
  #expect(file.incompleteMigrationWorkflowIDs == [
    "root", "parent", "partial", "missing", "a", "b", "duplicate", "ambiguous", "repeated",
  ])
  let withheld = file.incompleteMigrationWorkflowIDs
  let counts = file.workflowIDCounts
  let blockers = group.workflows.map {
    $0.blockingCommandIDs(modeIDs: nil, counts: counts, withheld: withheld)
  }
  #expect(blockers == [
    ["root-0"], ["parent-0"], ["disabled"], ["missing-0"], ["a-0"], ["b-0"], [], [],
    ["ambiguous-0"], nil, nil, ["repeated-0", "repeated-0"],
  ])
  #expect(try file.encoded() == original)
}

@Test(arguments: [
  ("LegacyAppFocusWorkflows.json", ["appFocus", "appFocus"]),
  ("LegacyWorkspaceWorkflows.json", ["workspace", "activatePreviousWorkspace"]),
  ("LegacyDynamicWorkspaceWorkflows.json", ["workspace", "assignToWorkspace", "moveToWorkspace", "workspace"]),
])
func `retired commands import as unsupported archives`(_ name: String, kinds: [String]) async throws {
  let url = fixtures.appending(path: name)
  let original = try Data(contentsOf: url)
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let file = try #require(preview.document.file)
  let workflows = file.configurations.flatMap(\.groups).flatMap(\.workflows)
  #expect(preview.originalSource == original)
  #expect(preview.requiresSeparateActivationReview)
  #expect(file.incompleteMigrationWorkflowIDs == Set(workflows.map(\.id)))
  try #require(workflows.count == kinds.count)
  #expect(file.activationReview().runnableWorkflows.isEmpty)
  for (workflow, kind) in zip(workflows, kinds) {
    try #require(workflow.commands.count == 1)
    let row = try #require(workflow.commands.first)
    #expect(row.retiredCommandName == (kind == "appFocus" ? "App Focus" : "Workspaces"))
    let payload = try #require(row.legacyPayload)
    let bytes = Data(payload.source.utf8)
    #expect(original.range(of: bytes) != nil)
    let envelope = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: [String: Any]])
    let bundled = try #require(envelope["bundledCommand"])
    let metadata = try #require(bundled["meta"] as? [String: Any])
    let variant = try #require(bundled["kind"] as? [String: Any])
    #expect(Array(variant.keys) == [kind])
    #expect(metadata["id"] as? String == row.id)
    #expect(metadata["enabled"] as? Bool == row.isEnabled)
    let saved = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: JSONEncoder().encode(row))
    #expect(saved.legacyPayload?.source.utf8.elementsEqual(payload.source.utf8) == true)
    #expect(saved.id == row.id)
    guard case .unsupported = row.content, case .unsupported = file.executionSupport(for: workflow) else {
      Issue.record("Expected \(row.name) to be preserved but unsupported")
      continue
    }
  }
}

@Test func `saved retired commands still decode but cannot run or bind`() async throws {
  let preview = try await ConfigurationWriter
    .prepareLegacyImport(from: fixtures.appending(path: "LegacyWorkspaceWorkflows.json"))
  var file = try #require(preview.document.file)
  let metadata = Command.Metadata(id: "command", name: "Retired command")
  let archive = try JSONDecoder().decode(ConfigurationDocument.ArchivedWorkspace.self, from: Data(#"""
  {"id":"workspace","appToggleModifiers":["~"],"defaultForDynamicWorkspace":true,"hideOtherApps":false,
   "applications":[{"bundleIdentifier":"com.apple.TextEdit","options":["onlyWhenRunning"]}]}
  """#.utf8))
  let commands: [ConfigurationDocument.CommandRow.Content] = [
    .appFocus(.init(
      bundleIdentifier: "com.apple.TextEdit", tiling: "center", createNewWindow: false,
      hideOtherApps: true, meta: metadata,
    )),
    .workspace(archive, metadata: metadata),
    .assignWorkspace(workspaceID: "workspace", metadata: metadata),
    .moveWorkspace(archive, metadata: metadata),
    .previousWorkspace(metadata),
  ]
  for content in commands {
    file.configurations[0].groups[0].workflows[0].commands = [.init(
      id: "command", name: "Retired command", isEnabled: true, kind: nil, content: content,
    )]
    file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 12, modifiers: [.control])
    file.requiresActivationReview = false
    let decoded = try JSONDecoder().decode(ConfigurationFile.self, from: JSONEncoder().encode(file))
    let workflow = decoded.configurations[0].groups[0].workflows[0]
    #expect(workflow.commands.first?.retiredCommandName != nil)
    if case .workspace = content {
      #expect(workflow.workspaceToggleModifiers == [.leftOption])
    } else {
      #expect(workflow.workspaceToggleModifiers == nil)
    }
    let withheld = decoded.incompleteMigrationWorkflowIDs
    let blockers = workflow.blockingCommandIDs(modeIDs: nil, counts: decoded.workflowIDCounts, withheld: withheld)
    #expect(blockers == ["command"])
    guard case .unsupported = decoded.executionSupport(for: workflow) else {
      Issue.record("Expected saved retired command to be unsupported")
      continue
    }

    #expect(decoded.keyboardActivations().isEmpty)
    #expect(decoded.activationReview().runnableWorkflows.isEmpty)
  }
}
