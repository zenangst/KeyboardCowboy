import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `inline JXA uses revisioned saves and refuses reloading a changed draft`() async throws {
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
  let create = try #require(configuration.renameDraft())
  try await configuration.saveInlineJXA(create, commandID: nil, source: "const app = Application.currentApplication();")
  let added = try #require(configuration.selectedWorkflow?.commands.last)
  #expect(added.editableInlineJXA == "const app = Application.currentApplication();")

  let edit = try #require(configuration.renameDraft())
  try await configuration.saveInlineJXA(edit, commandID: added.id, source: "Application('Finder').activate();")
  let saved = try ConfigurationReader.load(from: location.url)
  let file = try #require(saved.file)
  let last = try #require(file.workflow(at: original.address).commands.last)
  #expect(last.id == added.id && last.editableInlineJXA == "Application('Finder').activate();")
  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await configuration.saveInlineJXA(edit, commandID: added.id, source: "Application('Finder').activate();")
  }
  await #expect(throws: EditorConfiguration.CommandDraftError.changedCommand) {
    try await configuration.reloadCommandDraft(edit, commandID: added.id)
  }
  #expect(try ConfigurationReader.read(from: location.url) == saved.source)

  observer.cancel()
  await observer.value
}
