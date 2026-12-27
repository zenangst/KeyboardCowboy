import Commands
import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

enum ScriptToggleCase: CaseIterable {
  case disabledInterpreter, enabledInterpreter, disabledMenuShell, enabledMenuShell
  case disabledMenuAppleScript, enabledMenuAppleScript

  var enabled: Bool {
    self == .enabledInterpreter || self == .enabledMenuShell || self == .enabledMenuAppleScript
  }

  var menuSelection: Bool { self != .disabledInterpreter && self != .enabledInterpreter }
  var compiledAppleScript: Bool { self == .disabledMenuAppleScript || self == .enabledMenuAppleScript }
}

@Test(arguments: ScriptToggleCase.allCases)
@MainActor func `script toggle availability matches revision checked saves`(_ fixture: ScriptToggleCase) async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let original = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  try ConfigurationWriter.save(original.edit, at: location)
  let row = try scriptRow(fixture)
  let seeded = try await ConfigurationWriter.prepareEdit(in: original.edit.document) { file in
    try file.editWorkflow(at: original.address) { $0.commands = [] }
    if fixture.menuSelection {
      try file.setMenuBar(at: original.address, commandID: nil, tokens: [.menuItem(name: "Fixture")], application: nil)
      try file.appendMenuSelection(
        at: original.address, button: "Button", popup: "FixturePopup", title: "Selection",
        key: .init(label: "a"),
      )
    }
    try file.editWorkflow(at: original.address) {
      $0.commands.insert(row, at: fixture.compiledAppleScript ? 0 : $0.commands.endIndex)
    }
  }
  try ConfigurationWriter.save(seeded, at: location)

  let editor = EditorConfiguration()
  let observer = Task { await editor.watchConfiguration(at: location) }
  defer { observer.cancel() }
  let deadline = ContinuousClock.now + .seconds(3)
  while editor.document == nil, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  editor.selectWorkflow(original.address.workflowID)
  let draft = try #require(editor.renameDraft())
  let rows = try #require(editor.selectedWorkflow?.commands)
  #expect(ConfigurationFile.isMenuSelectionChain(rows) == fixture.menuSelection)
  #expect(rows.first { $0.id == row.id }?.isEffectivelyEnabled == fixture.enabled)

  let availability = await draft.commandActionAvailability()
  try expectMenuAndScriptActionParity(availability, draft: draft, rows: rows, script: row)
  #expect(try ConfigurationReader.read(from: location.url) == seeded.document.source)
  if fixture.enabled {
    try await editor.saveCommandEnabled(draft, commandID: row.id, isEnabled: false)
    let reopened = try #require(ConfigurationReader.load(from: location.url).file)
    let updated = try #require(try reopened.workflow(at: draft.address).commands.first { $0.id == row.id })
    #expect(updated.id == row.id && !updated.isEffectivelyEnabled)
    let next = try #require(editor.renameDraft())
    let updatedAvailability = await next.commandActionAvailability()
    // Disabling only changes the row override. The interpreter's metadata was already enabled.
    #expect(updatedAvailability.toggleable.contains(row.id) == !fixture.menuSelection)
  } else {
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try await editor.saveCommandEnabled(draft, commandID: row.id, isEnabled: true)
    }
    #expect(try ConfigurationReader.read(from: location.url) == seeded.document.source)
  }
}

private func expectMenuAndScriptActionParity(
  _ availability: ConfigurationFile.CommandActionAvailability,
  draft: EditorConfiguration.RenameDraft, rows: [ConfigurationDocument.CommandRow],
  script: ConfigurationDocument.CommandRow,
) throws {
  #expect(availability.toggleable.contains(script.id) == script.isEffectivelyEnabled)
  let file = try #require(draft.snapshot.file)
  for row in rows {
    var duplicate = file
    var toggle = file
    let duplicated = try? duplicate.duplicateCommand(row.id, at: draft.address)
    #expect(availability.duplicable.contains(row.id) == (duplicated != nil))
    let setEnabled = try? toggle.setCommandEnabled(!row.isEffectivelyEnabled, commandID: row.id, at: draft.address)
    #expect(availability.toggleable.contains(row.id) == (setEnabled != nil))
  }
}

private func scriptRow(_ fixture: ScriptToggleCase) throws -> ConfigurationDocument.CommandRow {
  let meta = Command.Metadata(id: "script", name: "Script", isEnabled: fixture.enabled)
  let interpreter = fixture.enabled ? "#!/usr/bin/env python3\n" : "#!/opt/homebrew/bin/fish\n"
  let source = fixture.menuSelection ? ":\n" : interpreter
  var script = fixture.compiledAppleScript
    ? Command.Script(kind: .appleScript(variant: .regular), source: .path("/Fixture.scpt"), meta: meta)
    : Command.Script(kind: .shellScript, source: .inline(source), meta: meta)
  if !fixture.compiledAppleScript { script.shellExecution = fixture.menuSelection ? .shell : .fileInterpreter }
  let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(script))
  var row: [String: Any] = [
    "id": meta.id, "name": meta.name, "isEnabled": fixture.enabled, "kind": "scriptCommand",
    "content": ["script": ["_0": payload]],
  ]
  if fixture.menuSelection, !fixture.compiledAppleScript { row["inlineShellRevision"] = UUID().uuidString }
  let bytes = try JSONSerialization.data(withJSONObject: row)
  return try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: bytes)
}
