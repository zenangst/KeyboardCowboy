import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let address = EditorFixture.target
private let shortcutName = "Legacy Shortcut (name)"
private let shortcutID = "51BB4E48-3F92-420E-87EE-B458FDF3231C"

@Test func `native upgrade keeps edited shortcut UUID instead of archived name`() async throws {
  let archived = Command.Shortcut(shortcutIdentifier: shortcutName, meta: .init(id: "shortcut", name: "Archived"))
  let archiveData = try JSONEncoder().encode(["runShortcut": archived])
  let archive = try #require(String(data: archiveData, encoding: .utf8))
  let edited = Command.Shortcut(
    shortcutIdentifier: shortcutID, meta: .init(delay: 12, id: "shortcut", name: "Edited", notification: .capsule),
  )
  let row = ConfigurationDocument.CommandRow(
    id: "shortcut", name: "Edited row", isEnabled: true, kind: "runShortcut",
    content: .shortcut(edited), legacyPayload: .init(archive),
  )
  let diagnostic = try #require(row.migrationDiagnostic)
  #expect(Data(diagnostic.originalSource.utf8) == archiveData)
  #expect(diagnostic.shortcutTarget == UUID(uuidString: shortcutID))
  #expect(row.migrationReview == nil)
  let snapshot = try EditorFixture.snapshot(commands: [row])
  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(snapshot.source, layout: layout)
  let document = try ConfigurationReader.parse(upgraded)
  let saved = try #require(document.file?.workflow(at: address).commands.first)
  let command = try #require(saved.editableRunShortcut)
  #expect(command.shortcutIdentifier == shortcutID)
  #expect(command.meta.delay == 12)
  #expect(command.meta.name == "Edited")
  #expect(command.meta.notification == .capsule)
  #expect(saved.legacyPayload == nil)
  #expect(saved.migrationDiagnostic == nil)
}

@Test func `unresolved shortcut name stays editable but is not a keyboard target`() throws {
  let row = ConfigurationDocument.CommandRow(
    id: "shortcut", name: "Shortcut", isEnabled: true, kind: "runShortcut",
    content: .shortcut(.init(shortcutIdentifier: shortcutName, meta: .init(id: "shortcut", name: "Shortcut"))),
  )
  let snapshot = try EditorFixture.snapshot(commands: EditorFixture.Workflow.nextWindow.commands + [row])
  let workflow = try #require(try snapshot.file?.workflow(at: address))
  #expect(!workflow.executionSupport.isRunnable)
  let saved = try #require(workflow.commands.last)
  #expect(saved.editableRunShortcut?.shortcutIdentifier == shortcutName)
  #expect(saved.keyboardShortcutTarget == nil)
}

@Test func `native upgrade preserves disabled shortcut metadata through save and reload`() async throws {
  let command = Command.Shortcut(
    shortcutIdentifier: shortcutName,
    meta: .init(delay: 20, id: "shortcut", name: "Custom Shortcut", isEnabled: false, variableName: "result"),
  )
  let archiveData = try JSONEncoder().encode(["runShortcut": command])
  let archive = try #require(String(data: archiveData, encoding: .utf8))
  let row = ConfigurationDocument.CommandRow(
    id: "shortcut", name: "Shortcut row", isEnabled: false, kind: "runShortcut",
    content: .shortcut(command), legacyPayload: .init(archive),
  )
  #expect(row.migrationDiagnostic?.originalSource == archive)
  #expect(row.migrationDiagnostic?.shortcutTarget == nil)
  let snapshot = try EditorFixture.snapshot(commands: [row])
  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(snapshot.source, layout: layout)

  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  try upgraded.write(to: location.url)
  let reloaded = try ConfigurationReader.load(from: location.url)
  let saved = try #require(reloaded.file?.workflow(at: address).commands.first)
  let savedCommand = try #require(saved.editableRunShortcut)
  #expect(saved.isEnabled == false)
  #expect(savedCommand.meta.isEnabled == false)
  #expect(savedCommand.meta.delay == 20)
  #expect(savedCommand.meta.variableName == "result")
  #expect(saved.legacyPayload == nil)
  #expect(saved.keyboardShortcutTarget == nil)
}

@Test func `malformed shortcut archive remains archived`() async throws {
  let archive = #"""
  {"runShortcut":{"shortcutIdentifier":"Legacy Shortcut (name)","meta":{"id":"shortcut","name":"Shortcut",
  "enabled":true},"future":true}}
  """#
  let row = ConfigurationDocument.CommandRow(
    id: "shortcut", name: "Shortcut", isEnabled: true, kind: "runShortcut",
    content: .shortcut(.init(shortcutIdentifier: shortcutName, meta: .init(id: "shortcut", name: "Shortcut"))),
    legacyPayload: .init(archive),
  )
  let snapshot = try EditorFixture.snapshot(commands: [row])
  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(snapshot.source, layout: layout)
  let saved = try #require(ConfigurationReader.parse(upgraded).file?.workflow(at: address).commands.first)
  #expect(saved.editableRunShortcut == nil)
  #expect(saved.legacyPayload?.source == archive)
}
