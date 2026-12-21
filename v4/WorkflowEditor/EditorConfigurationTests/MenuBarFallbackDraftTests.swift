import Commands
import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test(arguments: [false, true])
@MainActor func `Menu Bar fallback drafts require review of stale revisions`(commandChanged: Bool) async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let original = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(original.edit, at: location)
  let configuration = EditorConfiguration()
  let observer = Task { await configuration.watchConfiguration(at: location) }
  defer { observer.cancel() }

  try await waitForMenuBarRevision(original.edit.document, in: configuration)
  configuration.selectWorkflow(original.address.workflowID)
  let (row, proposed) = try await fallbackDraft(configuration)
  let draft = try #require(configuration.renameDraft())

  let external = try await ConfigurationWriter.prepareEdit(in: draft.snapshot) { file in
    if commandChanged {
      try file.setMenuBar(
        at: draft.address, commandID: row.id, tokens: [
          .menuItem(name: "File"),
          .menuItems(name: "Open…", fallbackName: "Cafe\u{301}"),
        ],
        application: nil,
      )
    } else {
      try file.editWorkflow(at: draft.address) { $0.name = "External name" }
    }
  }
  try external.document.source.write(to: location.url, options: .atomic)
  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await configuration.saveMenuBar(draft, commandID: row.id, tokens: proposed, application: nil)
  }
  try await waitForMenuBarRevision(external.document, in: configuration)

  if commandChanged {
    await #expect(throws: EditorConfiguration.CommandDraftError.changedCommand) {
      try await configuration.reloadCommandDraft(draft, commandID: row.id)
    }
    #expect(try ConfigurationReader.read(from: location.url) == external.document.source)
  } else {
    let (reviewed, workflow) = try await configuration.reloadCommandDraft(draft, commandID: row.id)
    #expect(workflow.name == "External name")
    #expect(try ConfigurationReader.read(from: location.url) == external.document.source)
    try await configuration.saveMenuBar(reviewed, commandID: row.id, tokens: proposed, application: nil)
    #expect(configuration.selectedWorkflow?.commands.last?.editableMenuBarCommand?.tokens == proposed)
    #expect(configuration.selectedWorkflow?.name == "External name")
  }

  observer.cancel()
  await observer.value
}

@MainActor private func waitForMenuBarRevision(
  _ revision: ConfigurationDocument,
  in configuration: EditorConfiguration,
) async throws {
  let deadline = ContinuousClock.now + .seconds(3)
  while configuration.document?.source != revision.source, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(configuration.document?.source == revision.source)
}

@MainActor private func fallbackDraft(
  _ configuration: EditorConfiguration,
) async throws -> (ConfigurationDocument.CommandRow, [Command.MenuBar.Token]) {
  let initial = try #require(configuration.renameDraft())
  var item = MenuBarPathFields.Item(.menuItem(name: "Open…"))
  item.hasFallback = true
  #expect(!item.isValid)
  item.fallbackName = "Caf\u{e9}"
  let items = [MenuBarPathFields.Item(.menuItem(name: "File")), item]
  try await configuration.saveMenuBar(initial, commandID: nil, tokens: items.map(\.token), application: nil)
  let row = try #require(configuration.selectedWorkflow?.commands.last)
  let command = try #require(row.editableMenuBarCommand)
  var path = command.tokens.map(MenuBarPathFields.Item.init)
  try #require(path.map(\.token) == items.map(\.token))
  path[1].fallbackName = " "
  #expect(!path[1].isValid)
  path[1].fallbackName = " Browse… "
  #expect(path[1].isValid)
  let proposed = path.map(\.token)
  return (row, proposed)
}
