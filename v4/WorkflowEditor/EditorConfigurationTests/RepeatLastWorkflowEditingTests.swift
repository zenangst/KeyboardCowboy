import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `adding Repeat Last rejects stale drafts and can save after reopening`() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  defer { try? FileManager.default.removeItem(at: home) }

  let original = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(original.edit, at: location)
  let empty = try await ConfigurationWriter.prepareEdit(in: original.edit.document) {
    try $0.editWorkflow(at: original.address) { $0.commands = [] }
  }
  try ConfigurationWriter.save(empty, at: location)
  let editor = EditorConfiguration()
  let observer = Task { await editor.watchConfiguration(at: location) }
  defer { observer.cancel() }

  try await waitForRepeatLastEditor { !editor.configurations.isEmpty }
  editor.selectWorkflow(original.address.workflowID)
  let draft = try #require(editor.renameDraft())
  let external = try await ConfigurationWriter.prepareEdit(in: draft.snapshot) {
    try $0.editWorkflow(at: draft.address) { $0.name = "External revision" }
  }
  try ConfigurationWriter.save(external, at: location)

  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await editor.addRepeatLastWorkflow(draft)
  }
  #expect(try ConfigurationReader.read(from: location.url) == external.document.source)

  try await waitForRepeatLastEditor { editor.selectedWorkflow?.name == "External revision" }
  let reopened = try await editor.reloadRenameDraft(draft)
  try await editor.addRepeatLastWorkflow(reopened)
  #expect(editor.selectedWorkflow?.name == "External revision")
  let rows = try #require(editor.selectedWorkflow?.commands)
  #expect(rows.count == 1)
  guard case .repeatLastWorkflow = try #require(rows.first).content else {
    Issue.record("Expected the saved Repeat Last command")
    return
  }

  #expect(try ConfigurationReader.load(from: location.url).file?.requiresActivationReview == true)

  observer.cancel()
  await observer.value
}

@MainActor private func waitForRepeatLastEditor(_ condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(3)
  while !condition(), ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(condition())
}
