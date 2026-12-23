import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `mode saves preserve the selected target and reject stale revisions`() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  defer { try? FileManager.default.removeItem(at: home) }

  let fixture = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../Scripts/Fixtures/LegacyUserModes.json")
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: fixture)
  try ConfigurationWriter.saveImport(imported, at: location)
  let editor = EditorConfiguration()
  let observer = Task { await editor.watchConfiguration(at: location) }
  defer { observer.cancel() }

  let deadline = ContinuousClock.now + .seconds(3)
  while editor.configurations.isEmpty, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  editor.selectWorkflow("disable")
  let draft = try #require(editor.renameDraft())
  try await editor.saveUserMode(draft, commandID: "disable-mode", action: .toggle, modeID: "other")
  let saved = try ConfigurationReader.load(from: location.url)
  let row = try #require(try saved.file?.workflow(at: draft.address).commands.first)
  #expect(row.editableUserMode?.action == .toggle && row.editableUserMode?.modeID == "other")
  #expect(row.legacyPayload == nil && row.id == "disable-mode")
  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await editor.saveUserMode(draft, commandID: nil, action: .enable, modeID: "shared")
  }
  #expect(try ConfigurationReader.read(from: location.url) == saved.source)
}
