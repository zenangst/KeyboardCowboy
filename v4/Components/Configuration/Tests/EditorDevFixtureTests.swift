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
  let runnable = Set(review.runnableWorkflows.map(\.id))
  #expect(runnable.isSuperset(of: ["next-window", "fill-window", "meeting-notes", "open-examples"]))
  #expect(runnable.isDisjoint(with: ["missing-targets", "unsupported-command", "disabled-group", "disabled-shortcut"]))
  #expect(review.applicationActivation?.workflowID == "notes-front")
  let shortcuts = review.keyboardActivations
  #expect(shortcuts.contains { $0.workflowID == "next-window" })
  #expect(Set(shortcuts.map(\.chord.modifiers.count)) == Set(1 ... 5))
  #expect(shortcuts.first { $0.workflowID == "scope-global" }?.excludedBundleIdentifiers == [
    "com.apple.Notes", "com.apple.TextEdit",
  ])
  #expect(!shortcuts.contains { $0.workflowID.hasPrefix("conflict-") })
  let chains = review.keyboardSequenceActivations
  let lengths = ConfigurationDocument.Workflow.KeyboardSequenceActivation.supportedLengths
  #expect(Set(chains.map(\.sequence.chords.count)) == Set(lengths))
  #expect(chains.contains { $0.sequence.leaderKey == true })
  #expect(chains.contains { $0.sequence.heldLeader == true && $0.sequence.allowRepeat == true })
  #expect(file.configuredKeyboardModes(in: "editor-dev").count == 2)
  let groups = file.configurations.flatMap(\.groups)
  #expect(file.configurations.contains { $0.groups.isEmpty })
  #expect(groups.contains { $0.workflows.isEmpty })
  #expect(Set(groups.map(\.color)).count >= 16)
  #expect(Set(workflows.map(\.id)).count == workflows.count)
}
