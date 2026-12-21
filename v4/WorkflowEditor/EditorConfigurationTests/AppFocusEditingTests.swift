import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `App Focus rejects a stale draft and saves after reviewing an unchanged row`() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let original = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(original.edit, at: location)
  let configuration = EditorConfiguration()
  let observer = Task { await configuration.watchConfiguration(at: location) }
  defer { observer.cancel() }

  try await waitForAppFocusRevision(original.edit.document, in: configuration)
  configuration.selectWorkflow(original.address.workflowID)
  let initial = try #require(configuration.renameDraft())
  try await configuration.saveAppFocus(
    initial, commandID: nil, bundleIdentifier: "*.*.current", tiling: nil, options: (
      createNewWindow: false,
      hideOtherApps: false,
    ),
  )
  let commandID = try #require(configuration.selectedWorkflow?.commands.last?.id)
  let draft = try #require(configuration.renameDraft())
  let external = try await ConfigurationWriter.prepareEdit(in: draft.snapshot) {
    try $0.editWorkflow(at: draft.address) { $0.name = "External name" }
  }
  try ConfigurationWriter.save(external, at: location)

  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await configuration.saveAppFocus(
      draft, commandID: commandID, bundleIdentifier: "*.*.previous", tiling: .center,
      options: (createNewWindow: false, hideOtherApps: true),
    )
  }
  #expect(try ConfigurationReader.read(from: location.url) == external.document.source)

  try await waitForAppFocusRevision(external.document, in: configuration)
  let (reviewed, _) = try await configuration.reloadCommandDraft(draft, commandID: commandID)
  try await configuration.saveAppFocus(
    reviewed, commandID: commandID, bundleIdentifier: "*.*.previous", tiling: .center,
    options: (createNewWindow: false, hideOtherApps: true),
  )
  let saved = try ConfigurationReader.load(from: location.url)
  let file = try #require(saved.file)
  let workflow = try file.workflow(at: draft.address)
  let row = try #require(workflow.commands.last)
  let focus = try #require(row.editableAppFocus)
  #expect(workflow.name == "External name")
  #expect(row.id == commandID)
  #expect(focus.bundleIdentifier == "*.*.previous")
  #expect(focus.tiling == .center)
  #expect(focus.createNewWindow == false)
  #expect(focus.hideOtherApps == true)
  observer.cancel()
  await observer.value
}

@MainActor private func waitForAppFocusRevision(
  _ revision: ConfigurationDocument, in configuration: EditorConfiguration,
) async throws {
  let deadline = ContinuousClock.now + .seconds(3)
  while configuration.document?.source != revision.source, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(configuration.document?.source == revision.source)
}
