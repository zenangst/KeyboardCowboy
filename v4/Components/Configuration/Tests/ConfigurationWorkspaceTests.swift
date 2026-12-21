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

@Test(arguments: ["LegacyWorkspaceWorkflows.json", "LegacyDynamicWorkspaceWorkflows.json"])
func `legacy workspace import preserves unsupported commands`(_ name: String) async throws {
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: fixtures.appending(path: name))
  let file = try #require(preview.document.file)
  let workflows = file.configurations.flatMap(\.groups).flatMap(\.workflows)
  #expect(!workflows.isEmpty)
  #expect(file.activationReview().runnableWorkflows.isEmpty)
  for workflow in workflows {
    let row = try #require(workflow.commands.first)
    #expect(row.legacyPayload != nil)
    guard case .unsupported = row.content, case .unsupported = file.executionSupport(for: workflow) else {
      Issue.record("Expected legacy Workspace \(row.name) to be preserved but unsupported")
      continue
    }
  }
}

@Test func `saved V 4 workspace commands still decode but cannot run or bind`() async throws {
  let preview = try await ConfigurationWriter
    .prepareLegacyImport(from: fixtures.appending(path: "LegacyWorkspaceWorkflows.json"))
  var file = try #require(preview.document.file)
  let metadata = Command.Metadata(id: "command", name: "Retired Workspace")
  let commands: [ConfigurationDocument.CommandRow.Content] = [
    .workspace(.init(id: "workspace", appToggleModifiers: ["~"], defaultForDynamicWorkspace: true), metadata: metadata),
    .assignWorkspace(workspaceID: "workspace", metadata: metadata),
    .moveWorkspace(.init(id: "workspace"), metadata: metadata),
    .previousWorkspace(metadata),
  ]
  for content in commands {
    file.configurations[0].groups[0].workflows[0].commands = [.init(
      id: "command", name: "Retired Workspace", isEnabled: true, kind: nil, content: content,
    )]
    file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 12, modifiers: [.control])
    file.requiresActivationReview = false
    let decoded = try JSONDecoder().decode(ConfigurationFile.self, from: JSONEncoder().encode(file))
    let workflow = decoded.configurations[0].groups[0].workflows[0]
    guard case .unsupported = decoded.executionSupport(for: workflow) else {
      Issue.record("Expected saved Workspace command to be unsupported")
      continue
    }

    #expect(decoded.keyboardActivations().isEmpty)
    #expect(decoded.activationReview().runnableWorkflows.isEmpty)
  }
}
