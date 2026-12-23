import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `keyboard panel drafts save actions and reject stale revisions`() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let original = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(original.edit, at: location)
  let configuration = EditorConfiguration()
  let observer = Task { await configuration.watchConfiguration(at: location) }
  defer { observer.cancel() }

  let deadline = ContinuousClock.now + .seconds(3)
  while configuration.configurations.isEmpty, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  configuration.selectWorkflow(original.address.workflowID)
  while let command = configuration.selectedWorkflow?.commands.first {
    try await configuration.removeCommand(try #require(configuration.renameDraft()), commandID: command.id)
  }
  let draft = try #require(configuration.renameDraft())
  try await configuration.saveKeyboardPanel(draft, commandID: nil, action: .recordMacro)
  let added = try #require(configuration.selectedWorkflow?.commands.first)
  #expect(added.editableKeyboardPanel == .recordMacro)

  let edit = try #require(configuration.renameDraft())
  try await configuration.saveKeyboardPanel(edit, commandID: added.id, action: .removeMacro)
  let saved = try ConfigurationReader.load(from: location.url)
  let row = try #require(saved.configurations.first?.groups.first?.workflows.first?.commands.first)
  #expect(row.id == added.id && row.editableKeyboardPanel == .removeMacro)
  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await configuration.saveKeyboardPanel(edit, commandID: added.id, action: .recordMacro)
  }
  #expect(try ConfigurationReader.read(from: location.url) == saved.source)
}
