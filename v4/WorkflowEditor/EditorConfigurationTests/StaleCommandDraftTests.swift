import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test @MainActor func `duplicate availability matches saved schema one commands`() async throws {
  try await withCommandDraft { editor, location, draft, archivedID in
    let payload = try JSONDecoder().decode(LegacyJSON.self, from: Data(#""{}""#.utf8))
    let external = try await ConfigurationWriter.prepareEdit(in: draft.snapshot) {
      try $0.editWorkflow(at: draft.address) { workflow in
        let index = try #require(workflow.commands.firstIndex { $0.id == archivedID })
        workflow.commands[index].legacyPayload = payload
      }
    }
    try ConfigurationWriter.save(external, at: location)
    try await waitForRevision(external.document, in: editor)

    let current = try #require(editor.renameDraft())
    let native = try #require(editor.selectedWorkflow?.commands.first)
    #expect(await current.commandActionAvailability().duplicable == [native.id])
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedWorkflowDuplication) {
      try await editor.duplicateCommand(current, commandID: archivedID)
    }
    #expect(try ConfigurationReader.read(from: location.url) == external.document.source)
    try await editor.duplicateCommand(current, commandID: native.id)
    let reopened = try #require(ConfigurationReader.load(from: location.url).file)
    let rows = try reopened.workflow(at: draft.address).commands
    #expect(rows.count == 3 && rows[1].id != native.id && rows[1].kind == native.kind)
    #expect(rows.last?.legacyPayload?.source == payload.source)
    #expect(rows.last?.isEffectivelyEnabled == false)
  }
}

@Test @MainActor func `reload keeps a draft for an unchanged command after it moves`() async throws {
  try await withCommandDraft { configuration, location, draft, commandID in
    let proposedText = "My draft"
    let external = try await ConfigurationWriter.prepareEdit(in: draft.snapshot) {
      try $0.editWorkflow(at: draft.address) { $0.name = "External name" }
      try $0.moveCommand(commandID, direction: .up, at: draft.address)
    }
    try external.document.source.write(to: location.url, options: .atomic)
    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await configuration.saveCommandText(
        draft,
        commandID: commandID,
        input: proposedText,
        mode: .paste,
        actions: [.insertEnter],
      )
    }
    try await waitForRevision(external.document, in: configuration)

    let (reviewed, workflow) = try await configuration.reloadCommandDraft(draft, commandID: commandID)
    let row = try #require(workflow.commands.first)
    #expect(row.id == commandID)
    #expect(!row.isEffectivelyEnabled)
    #expect(configuration.matches(reviewed))
    #expect(try ConfigurationReader.read(from: location.url) == external.document.source)

    try await configuration.saveCommandText(
      reviewed,
      commandID: commandID,
      input: proposedText,
      mode: .paste,
      actions: [.insertEnter],
    )
    let saved = try ConfigurationReader.load(from: location.url)
    let savedFile = try #require(saved.file)
    let savedWorkflow = try savedFile.workflow(at: draft.address)
    let savedRow = try #require(savedWorkflow.commands.first)
    guard case let .text(command) = savedRow.content, case let .insertText(insertion) = command.kind else {
      Issue.record("Expected an Insert Text command")
      return
    }

    #expect(insertion.input == proposedText)
    #expect(insertion.mode == .paste && insertion.actions == [.insertEnter])
    #expect(savedWorkflow.name == "External name")
    #expect(savedRow.id == commandID)
    #expect(savedRow.name == row.name)
    #expect(!savedRow.isEffectivelyEnabled)
  }
}

@Test @MainActor func `reload does not append a new command before save`() async throws {
  try await withCommandDraft { configuration, location, draft, _ in
    let external = try await ConfigurationWriter.prepareEdit(in: draft.snapshot) {
      try $0.editWorkflow(at: draft.address) { $0.name = "External name" }
    }
    try external.document.source.write(to: location.url, options: .atomic)
    try await waitForRevision(external.document, in: configuration)

    let (reviewed, workflow) = try await configuration.reloadCommandDraft(draft, commandID: nil)
    #expect(try ConfigurationReader.read(from: location.url) == external.document.source)

    try await configuration.saveCommandText(reviewed, commandID: nil, input: "My draft")
    #expect(configuration.selectedWorkflow?.commands.count == workflow.commands.count + 1)
    #expect(configuration.selectedWorkflow?.name == "External name")
  }
}

@Test @MainActor func `Window System edits preserve row identity and reject stale saves`() async throws {
  try await withCommandDraft { configuration, location, draft, neighborID in
    try await configuration.saveWindowSystem(draft, commandID: nil, kind: .fillAllOpenWindows)
    let row = try #require(configuration.selectedWorkflow?.commands.last)
    #expect(row.editableWindowSystem?.kind == .fillAllOpenWindows)
    #expect(configuration.canStartCommandDraft(for: row))

    let edit = try #require(configuration.renameDraft())
    try await configuration.saveWindowSystem(edit, commandID: row.id, kind: .minimizeAllOpenWindows)
    let saved = try ConfigurationReader.load(from: location.url)
    let workflow = try #require(try saved.file?.workflow(at: draft.address))
    #expect(workflow.commands.last?.id == row.id)
    #expect(workflow.commands.last?.editableWindowSystem?.kind == .minimizeAllOpenWindows)
    #expect(workflow.commands.first { $0.id == neighborID }?.isEffectivelyEnabled == false)
    #expect(!configuration.canStartCommandDraft(for: row))
    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await configuration.saveWindowSystem(edit, commandID: row.id, kind: .fillAllOpenWindows)
    }
    #expect(try ConfigurationReader.read(from: location.url) == saved.source)
  }
}

enum ExternalCommandChange: CaseIterable {
  case edited, deleted, duplicated, replaced
}

@Test(arguments: ExternalCommandChange.allCases)
@MainActor func `reload refuses a changed or unidentifiable command row`(_ change: ExternalCommandChange) async throws {
  try await withCommandDraft { configuration, location, draft, commandID in
    let (reviewed, workflow) = try await configuration.reloadCommandDraft(draft, commandID: commandID)
    let row = try #require(workflow.commands.first { $0.id == commandID })
    let external = try await ConfigurationWriter.prepareEdit(in: draft.snapshot) { file in
      switch change {
      case .edited:
        try file.setCommandText(at: draft.address, commandID: commandID, input: "Original text", mode: .typing)
      case .deleted:
        try file.removeCommand(commandID, at: draft.address)
      case .duplicated:
        try file.editWorkflow(at: draft.address) { $0.commands.append($0.commands[1]) }
      case .replaced:
        try file.editWorkflow(at: draft.address) { workflow in
          let other = workflow.commands[0]
          let encoded = try JSONEncoder().encode(other)
          let json = try #require(String(data: encoded, encoding: .utf8))
          let replacement = json.replacingOccurrences(of: other.id, with: commandID)
          workflow.commands[1] = try JSONDecoder().decode(
            ConfigurationDocument.CommandRow.self,
            from: Data(replacement.utf8),
          )
        }
      }
    }
    try external.document.source.write(to: location.url, options: .atomic)
    try await waitForRevision(external.document, in: configuration)
    #expect(!configuration.matches(reviewed))
    #expect(!configuration.canStartCommandDraft(for: row))

    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await configuration.saveCommandText(reviewed, commandID: commandID, input: "My draft")
    }
    switch change {
    case .edited, .replaced:
      await #expect(throws: EditorConfiguration.CommandDraftError.changedCommand) {
        try await configuration.reloadCommandDraft(reviewed, commandID: commandID)
      }
    case .deleted, .duplicated:
      await #expect(throws: ConfigurationWriter.SaveError.commandNotFound) {
        try await configuration.reloadCommandDraft(reviewed, commandID: commandID)
      }
    }
    #expect(try ConfigurationReader.read(from: location.url) == external.document.source)
  }
}

@MainActor private func withCommandDraft(
  _ test: (EditorConfiguration, ConfigurationLocation, EditorConfiguration.RenameDraft, String) async throws -> Void,
) async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let original = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(original.edit, at: location)
  let configuration = EditorConfiguration()
  let observer = Task { await configuration.watchConfiguration(at: location) }
  defer { observer.cancel() }

  try await waitForRevision(original.edit.document, in: configuration)
  configuration.selectWorkflow(original.address.workflowID)
  let initial = try #require(configuration.renameDraft())
  try await configuration.saveCommandText(initial, commandID: nil, input: "Original text")
  let commandID = try #require(configuration.selectedWorkflow?.commands.last?.id)
  let withText = try #require(configuration.renameDraft())
  try await configuration.saveCommandEnabled(withText, commandID: commandID, isEnabled: false)
  let draft = try #require(configuration.renameDraft())
  try await test(configuration, location, draft, commandID)

  observer.cancel()
  await observer.value
}

@MainActor private func waitForRevision(
  _ revision: ConfigurationDocument,
  in configuration: EditorConfiguration,
) async throws {
  let deadline = ContinuousClock.now + .seconds(3)
  while configuration.document?.source != revision.source, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(configuration.document?.source == revision.source)
}
