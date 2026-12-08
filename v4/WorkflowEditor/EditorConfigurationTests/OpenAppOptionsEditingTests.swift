import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `Open App option saves use the editor revision and activation review`() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let seed = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(seed.edit, at: location)
  let original = try await ConfigurationWriter.prepareEdit(in: seed.edit.document) {
    try $0.editWorkflow(at: seed.address) { $0.commands = [] }
    try $0.appendOpenApp(at: seed.address, application: .init(
      bundleIdentifier: "com.example.App", bundleName: "Example", path: "/Example.app",
    ), modifiers: [.background])
    try $0.editWorkflow(at: seed.address) { $0.keyboardActivation = .init(keyCode: 12, modifiers: [.control]) }
    $0.requiresActivationReview = false
  }
  try ConfigurationWriter.save(original, at: location)

  let editor = EditorConfiguration()
  let observer = Task { await editor.watchConfiguration(at: location) }
  defer { observer.cancel() }
  let deadline = ContinuousClock.now + .seconds(3)
  while editor.document?.source != original.document.source, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  editor.selectWorkflow(seed.address.workflowID)
  let draft = try #require(editor.renameDraft())
  let row = try #require(editor.selectedWorkflow?.commands.first)
  let app = try #require(row.editableOpenAppCommand?.application)
  #expect(draft.snapshot.file?.keyboardActivations().isEmpty == true)

  try await editor.saveOpenApp(draft, commandID: row.id, application: app, modifiers: [.onlyIfNotRunning])
  let pending = try ConfigurationReader.load(from: location.url)
  let pendingFile = try #require(pending.file)
  #expect(pendingFile.requiresActivationReview)
  #expect(throws: ConfigurationFile.RunBlocker.pendingReview) {
    try pendingFile.workflowForRun(seed.address.workflowID)
  }
  #expect(editor.selectedWorkflow?.commands.first?.editableOpenAppCommand?.modifiers == [.onlyIfNotRunning])
  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await editor.saveOpenApp(draft, commandID: row.id, application: app, modifiers: [])
  }
  #expect(try ConfigurationReader.read(from: location.url) == pending.source)
  let review = try #require(editor.activationDraft())
  #expect(review.review.keyboardActivations.map(\.workflowID) == [seed.address.workflowID])
  try await editor.approveActivation(review)
  let approved = try ConfigurationReader.load(from: location.url)
  #expect(approved.file?.keyboardActivations().map(\.workflowID) == [seed.address.workflowID])

  observer.cancel()
  await observer.value
}
