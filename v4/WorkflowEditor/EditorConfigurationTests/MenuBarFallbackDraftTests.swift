import Commands
import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `compiled path drafts preserve siblings and reject stale saves`() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let seed = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(seed.edit, at: location)
  let editor = EditorConfiguration()
  let observer = Task { await editor.watchConfiguration(at: location) }
  defer { observer.cancel() }
  try await waitForMenuBarRevision(seed.edit.document, in: editor)
  editor.selectWorkflow(seed.address.workflowID)
  let first = try #require(editor.selectedWorkflow?.commands.first?.id)
  let revision = try #require(editor.renameDraft())
  let draft = DetailSplit.CommandsSection.Draft(revision: revision, commandID: nil, kind: .compiledAppleScriptPath)
  var values = DetailSplit.CommandsSection.Values()
  values.input = "~/inert.scpt"
  try await values.save(draft, configuration: editor)
  await #expect(throws: ConfigurationWriter.SaveError.conflict) { try await values.save(draft, configuration: editor) }
  let added = try ConfigurationReader.load(from: location.url)
  try await waitForMenuBarRevision(added, in: editor)
  let current = try #require(editor.renameDraft())
  let id = try #require(editor.selectedWorkflow?.commands.last?.id)
  let edit = DetailSplit.CommandsSection.Draft(revision: current, commandID: id, kind: .compiledAppleScriptPath)
  values.input = "~/e\u{301}.scpt"
  try await values.save(edit, configuration: editor)
  let saved = try #require(try ConfigurationReader.load(from: location.url).file)
  let rows = try saved.workflow(at: seed.address).commands
  #expect(rows.map(\.id) == [first, id])
  #expect(rows.last?.editableAppleScriptPath?.utf8.elementsEqual(values.input.utf8) == true)
  #expect(saved.requiresActivationReview)
}

@Test @MainActor func `manual key identifier uses the reviewed revision and preserves the key`() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let seed = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(seed.edit, at: location)
  let key = try await ConfigurationWriter.prepareEdit(in: seed.edit.document) { file in
    try file.editWorkflow(at: seed.address) { $0.commands = [] }
    let playback = Command.KeyboardSequence.LayoutPlayback(keys: [.init(label: "A")], iterations: 1)
    try file.setLayoutPlayback(at: seed.address, commandID: nil, playback: playback)
  }
  try ConfigurationWriter.save(key, at: location)
  let editor = EditorConfiguration()
  let observer = Task { await editor.watchConfiguration(at: location) }
  defer { observer.cancel() }
  try await waitForMenuBarRevision(key.document, in: editor)
  editor.selectWorkflow(seed.address.workflowID)
  let revision = try #require(editor.renameDraft())
  let rows = try #require(editor.selectedWorkflow?.commands)
  let kind = DetailSplit.CommandsSection.Draft.Kind.element(in: rows, adding: true)
  guard case .uiElementButton(false, false, true) = kind else {
    Issue.record("Expected fixed fields")
    return
  }

  let draft = DetailSplit.CommandsSection.Draft(revision: revision, commandID: nil, kind: kind)
  var values = DetailSplit.CommandsSection.Values()
  values.buttonRole = .wildcard
  values.buttonProperty = .identifier
  values.input = " exact "
  try await values.save(draft, configuration: editor)
  await #expect(throws: ConfigurationWriter.SaveError.conflict) { try await values.save(draft, configuration: editor) }
  let saved = try #require(try ConfigurationReader.load(from: location.url).file)
  let edited = try saved.workflow(at: seed.address).commands
  try #require(ConfigurationFile.isKeyElementChain(edited))
  #expect(saved.requiresActivationReview && edited[0].id == rows[0].id)
  #expect(edited[1].editableUIElementButton?.value == values.input)
}

@Test @MainActor func `manual menu buttons save together and reject stale revisions`() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let seed = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(seed.edit, at: location)
  let menu = try await ConfigurationWriter.prepareEdit(in: seed.edit.document) { file in
    try file.editWorkflow(at: seed.address) { $0.commands = [] }
    try file.setMenuBar(at: seed.address, commandID: nil, tokens: [.menuItem(name: "View")], application: nil)
  }
  try ConfigurationWriter.save(menu, at: location)
  let editor = EditorConfiguration()
  let observer = Task { await editor.watchConfiguration(at: location) }
  defer { observer.cancel() }
  try await waitForMenuBarRevision(menu.document, in: editor)
  editor.selectWorkflow(seed.address.workflowID)
  let draft = try #require(editor.renameDraft())
  try await editor.addMenuButtons(draft, first: " First ", second: "Second")
  let rows = try #require(editor.selectedWorkflow?.commands)
  try #require(ConfigurationFile.isMenuButtonChain(rows))
  #expect(rows[1].editableUIElementButton?.value == " First ")
  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await editor.addMenuButtons(draft, first: "Other", second: "Other")
  }
  let current = try #require(editor.renameDraft())
  try await editor.saveUIElementButton(
    current, commandID: rows[2].id, role: .button, property: .title, value: "Edited",
  )
  let saved = try #require(try ConfigurationReader.load(from: location.url).file)
  let edited = try saved.workflow(at: seed.address).commands
  #expect(saved.requiresActivationReview && edited.map(\.id) == rows.map(\.id))
  #expect(edited[2].editableUIElementButton?.value == "Edited")
  observer.cancel()
  await observer.value
}

@Test(arguments: ["menu", "selection", "click", "key-click"])
@MainActor func `manual final key saves exact values and rejects stale revisions`(_ prefix: String) async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let seed = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(seed.edit, at: location)
  let initial = try await ConfigurationWriter.prepareEdit(in: seed.edit.document) { file in
    try file.editWorkflow(at: seed.address) { $0.commands = [] }
    if prefix == "menu" || prefix == "selection" {
      try file.setMenuBar(at: seed.address, commandID: nil, tokens: [.menuItem(name: "View")], application: nil)
    } else {
      if prefix == "key-click" {
        try file.setSentKeystrokes(at: seed.address, commandID: nil, keys: [.init(keyCode: 0)])
      }
      try file.setMouseClick(at: seed.address, commandID: nil, kind: .click(.focused(.trailing)))
    }
  }
  try ConfigurationWriter.save(initial, at: location)
  let editor = EditorConfiguration()
  let observer = Task { await editor.watchConfiguration(at: location) }
  defer { observer.cancel() }
  try await waitForMenuBarRevision(initial.document, in: editor)
  editor.selectWorkflow(seed.address.workflowID)
  let revision = try #require(editor.renameDraft())
  #expect(ConfigurationFile.canAppendFinalKey(to: editor.selectedWorkflow?.commands ?? []))
  var values = DetailSplit.CommandsSection.Values()
  values.input = " Continue "
  values.finalKeyText = " Exact text "
  values.firstMenuButtonTitle = " Button "
  values.popupIdentifier = "popup-id"
  let draft = DetailSplit.CommandsSection.Draft(
    revision: revision, commandID: nil,
    kind: prefix == "selection" ? .menuSelection : .finalKey(menu: prefix == "menu"),
  )
  #expect(!values.canSave(draft.kind))
  values.layoutPlaybackKeys = [.init(label: "A"), .init(label: "B")]
  #expect(!values.canSave(draft.kind))
  values.layoutPlaybackKeys = [.init(label: "é", modifiers: [.rightOption, .shift])]
  #expect(values.canSave(draft.kind))
  try await values.save(draft, configuration: editor)
  await #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try await values.save(draft, configuration: editor)
  }
  let saved = try #require(try ConfigurationReader.load(from: location.url).file)
  let rows = try saved.workflow(at: seed.address).commands
  try verifyFinalKeyRows(rows, prefix: prefix, values: values)
  #expect(saved.requiresActivationReview)
  observer.cancel()
  await observer.value
}

@MainActor private func verifyFinalKeyRows(
  _ rows: [ConfigurationDocument.CommandRow], prefix: String, values: DetailSplit.CommandsSection.Values,
) throws {
  if prefix == "selection" {
    try #require(ConfigurationFile.isMenuSelectionChain(rows))
    #expect(rows[1].editableUIElementButton?.value == values.firstMenuButtonTitle)
    #expect(rows[2].editableUIElementButton?.value == values.popupIdentifier)
  } else {
    try #require(ConfigurationFile.isFinalKeyChain(rows))
  }
  guard case .uiElementButton(false, false, true) = DetailSplit.CommandsSection.Draft.Kind.element(
    in: rows, adding: false,
  ) else {
    Issue.record("Expected a fixed manual match, not a menu handoff")
    return
  }

  if prefix == "menu" { #expect(rows[1].editableUIElementButton?.value == values.finalKeyText) }
  if prefix == "key-click" { #expect(rows[0].editableKeyboardSequence?.keys == [.init(keyCode: 0)]) }
  #expect(rows[rows.count - 2].editableUIElementButton?.value == values.input)
  let keys = rows.last?.editableKeyboardSequence?.layoutPlayback?.keys
  #expect(keys == [.init(label: "é", modifiers: [.rightOption, .shift])])
}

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
