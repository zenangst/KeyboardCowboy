import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `mouse click saves through editor drafts and rejects a stale draft`() async throws {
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
  let draft = try #require(configuration.renameDraft())
  try await configuration.saveMouseClick(draft, commandID: nil, anchor: .center)
  let added = try #require(configuration.selectedWorkflow?.commands.last)
  #expect(added.editableMouseClick?.kind == .click(.focused(.center)))

  let edit = try #require(configuration.renameDraft())
  try await configuration.saveMouseClick(edit, commandID: added.id, anchor: .bottom)
  let saved = try ConfigurationReader.load(from: location.url)
  let last = try #require(saved.configurations.first?.groups.first?.workflows.first?.commands.last)
  #expect(last.id == added.id)
  #expect(last.editableMouseClick?.kind == .click(.focused(.bottom)))
  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await configuration.saveMouseClick(edit, commandID: added.id, anchor: .top)
  }
  #expect(try ConfigurationReader.read(from: location.url) == saved.source)

  observer.cancel()
  await observer.value
}
