import Configuration
import Foundation
import Testing

@Test func `editor dev fixture is editable and previews only supported workflows`() async throws {
  let fixture = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "Scripts/Fixtures/EditorDevWorkflows.json")
  let document = try ConfigurationReader.load(from: fixture)
  #expect(ConfigurationWriter.isEditable(document))

  let address = ConfigurationWriter.WorkflowAddress(
    configurationID: "editor-dev", groupID: "targets", workflowID: "unsupported-command",
  )
  let edit = try await ConfigurationWriter.prepareEdit(in: document) {
    try $0.editWorkflow(at: address) { $0.name = "Renamed Unsupported Workflow" }
  }
  let file = try #require(edit.document.file)
  #expect(file.requiresActivationReview)

  let workflows = file.configurations.flatMap(\.groups).flatMap(\.workflows)
  for id in ["missing-targets", "unsupported-command"] {
    let workflow = try #require(workflows.first { $0.id == id })
    guard case .unsupported = file.executionSupport(for: workflow) else {
      Issue.record("Expected \(id) to remain unsupported")
      continue
    }
  }
  #expect(workflows.first { $0.id == address.workflowID }?.name == "Renamed Unsupported Workflow")
  let review = file.activationReview()
  #expect(review.runnableWorkflows.map(\.id) == ["next-window", "fill-window", "meeting-notes", "open-examples"])
  #expect(review.keyboardActivations.map(\.workflowID) == ["next-window"])
}
