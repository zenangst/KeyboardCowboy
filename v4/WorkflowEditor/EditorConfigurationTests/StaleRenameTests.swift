import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `stale rename requires reload and a separate save`() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  defer { try? FileManager.default.removeItem(at: home) }

  let original = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(original.edit, at: location)
  let configuration = EditorConfiguration()
  let observer = Task { await configuration.watchConfiguration(at: location) }
  defer { observer.cancel() }

  try await waitFor { !configuration.configurations.isEmpty }
  configuration.selectWorkflow(original.address.workflowID)
  let draft = try #require(configuration.renameDraft())
  let external = try await ConfigurationWriter.prepareEdit(in: draft.snapshot) {
    try $0.editWorkflow(at: draft.address) { $0.name = "External name" }
  }
  try external.document.source.write(to: location.url, options: .atomic)

  let proposedName = "My draft"
  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await configuration.saveRename(draft, name: proposedName)
  }
  #expect(try ConfigurationReader.read(from: location.url) == external.document.source)
  try await waitFor { configuration.selectedWorkflow?.name == "External name" }
  #expect(!configuration.matches(draft))

  let reviewed = try await configuration.reloadRenameDraft(draft)
  #expect(reviewed.address == draft.address)
  #expect(reviewed.name == "External name")
  #expect(draft.name == "Next Window")
  #expect(try ConfigurationReader.read(from: location.url) == external.document.source)

  try await configuration.saveRename(reviewed, name: proposedName)
  #expect(configuration.selectedWorkflow?.name == proposedName)
  let secondDraft = try #require(configuration.renameDraft())
  let empty = try JSONEncoder().encode(ConfigurationFile(configurations: []))
  try empty.write(to: location.url, options: .atomic)
  try await waitFor { configuration.selectedWorkflow == nil }

  #expect(!configuration.matches(secondDraft))
  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await configuration.reloadRenameDraft(secondDraft)
  }
  #expect(try ConfigurationReader.read(from: location.url) == empty)

  observer.cancel()
  await observer.value
}

@MainActor private func waitFor(_ condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(3)
  while !condition(), ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(condition())
}
