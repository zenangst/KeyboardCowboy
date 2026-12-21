import ApplicationCatalog
import Commands
import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test(arguments: [Command.Application.Action.open, .close, .hide, .unhide])
@MainActor func `App action creation and edits use the editor revision and activation review`(
  action: Command.Application.Action,
) async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let seed = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(seed.edit, at: location)
  let original = try await ConfigurationWriter.prepareEdit(in: seed.edit.document) {
    try $0.editWorkflow(at: seed.address) { $0.commands = [] }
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
  let creation = try #require(editor.renameDraft())
  let app = ApplicationCatalog.Application(
    bundleIdentifier: "com.example.App",
    bundleName: "Example",
    path: "/Example.app",
  )
  let initialOptions: Set<Command.Application.Modifier> = action == .open ? [.background] : []
  try await editor.saveApplicationCommand(
    creation,
    commandID: nil,
    action: action,
    application: app,
    modifiers: initialOptions,
  )
  let row = try #require(editor.selectedWorkflow?.commands.first)
  let saved = try #require(row.editableApplicationCommand)
  #expect(row.name == "\(action.displayValue) App")
  #expect(row.isEnabled == true && row.id == saved.meta.id && UUID(uuidString: row.id) != nil)
  #expect(saved.action == action && saved.application == app && saved.modifiers == initialOptions)
  #expect(editor.document?.file?.requiresActivationReview == true)
  let initialReview = try #require(editor.activationDraft())
  #expect(initialReview.review.runnableWorkflows.map(\.id) == [seed.address.workflowID])
  #expect(initialReview.review.keyboardActivations.isEmpty)
  try await editor.approveActivation(initialReview)

  try await checkEdits(editor, location: location, workflowID: seed.address.workflowID, row: row, original: saved)

  observer.cancel()
  await observer.value
}

@MainActor private func checkEdits(
  _ editor: EditorConfiguration, location: ConfigurationLocation, workflowID: String,
  row: ConfigurationDocument.CommandRow, original: Command.Application,
) async throws {
  let action = original.action
  let draft = try #require(editor.renameDraft())
  let target = ApplicationCatalog.Application(bundleIdentifier: "com.example.New", bundleName: "New", path: "/New.app")
  let options: Set<Command.Application.Modifier> = action == .open ? [.switchSpace, .waitForAppToLaunch] : []

  try await editor.saveApplicationCommand(
    draft,
    commandID: row.id,
    action: action,
    application: target,
    modifiers: options,
  )
  let pending = try ConfigurationReader.load(from: location.url)
  let pendingFile = try #require(pending.file)
  #expect(pendingFile.requiresActivationReview)
  #expect(throws: ConfigurationFile.RunBlocker.pendingReview) {
    try pendingFile.workflowForRun(workflowID)
  }
  let updated = try #require(editor.selectedWorkflow?.commands.first?.editableApplicationCommand)
  #expect(updated.action == action && updated.application == target && updated.modifiers == options)
  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await editor.saveApplicationCommand(
      draft,
      commandID: row.id,
      action: action,
      application: original.application,
      modifiers: [],
    )
  }
  await #expect(throws: EditorConfiguration.CommandDraftError.changedCommand) {
    try await editor.reloadCommandDraft(draft, commandID: row.id)
  }
  #expect(try ConfigurationReader.read(from: location.url) == pending.source)
  let review = try #require(editor.activationDraft())
  let expectedKeyboardWorkflows = action == .open ? [workflowID] : []
  #expect(review.review.runnableWorkflows.map(\.id) == [workflowID])
  #expect(review.review.keyboardActivations.map(\.workflowID) == expectedKeyboardWorkflows)
  try await editor.approveActivation(review)
  let approved = try ConfigurationReader.load(from: location.url)
  #expect(approved.file?.keyboardActivations().map(\.workflowID) == expectedKeyboardWorkflows)
}
