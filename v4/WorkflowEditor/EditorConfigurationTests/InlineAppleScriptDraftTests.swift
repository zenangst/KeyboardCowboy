import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `inline AppleScript uses revisioned editor saves and refuses reloading a changed command draft`(
) async throws {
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
  try await configuration.saveInlineAppleScript(create, commandID: nil, source: "-- first fixture")
  let added = try #require(configuration.selectedWorkflow?.commands.last)
  #expect(added.editableInlineAppleScript?.source == "-- first fixture")

  let edit = try #require(configuration.renameDraft())
  try await configuration.saveInlineAppleScript(edit, commandID: added.id, source: "-- second fixture")
  let saved = try ConfigurationReader.load(from: location.url)
  let file = try #require(saved.file)
  let last = try #require(file.workflow(at: original.address).commands.last)
  #expect(last.id == added.id && last.editableInlineAppleScript?.source == "-- second fixture")
  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await configuration.saveInlineAppleScript(edit, commandID: added.id, source: "-- stale fixture")
  }
  await #expect(throws: EditorConfiguration.CommandDraftError.changedCommand) {
    try await configuration.reloadCommandDraft(edit, commandID: added.id)
  }
  #expect(try ConfigurationReader.read(from: location.url) == saved.source)

  observer.cancel()
  await observer.value
}
