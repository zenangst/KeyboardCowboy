import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `tidy windows refuses to save from a stale revision`() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  defer { try? FileManager.default.removeItem(at: home) }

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
  let external = try await ConfigurationWriter.prepareEdit(in: draft.snapshot) {
    try $0.editWorkflow(at: draft.address) { $0.name = "External change" }
  }
  try ConfigurationWriter.save(external, at: location)

  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await configuration.saveWindowTidy(draft, commandID: nil, rules: [])
  }
  #expect(try ConfigurationReader.read(from: location.url) == external.document.source)
}
