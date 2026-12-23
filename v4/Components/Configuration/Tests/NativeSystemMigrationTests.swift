import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let address = EditorFixture.target

@Test func `system upgrade cannot revive an archived metadata mismatch`() async throws {
  let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let row = ConfigurationDocument.CommandRow(
    id: "system", name: "Edited", isEnabled: true, kind: "systemCommand",
    content: .dock(.missionControl, metadata: .init(id: "system", name: "Edited")),
    legacyPayload: .init(
      #"{"systemCommand":{"kind":"missionControl","meta":{"id":"system","name":"Original","enabled":true}}}"#,
    ),
  )
  var file = try #require(try EditorFixture.snapshot(commands: [row]).file)
  var route = ConfigurationFile.ImportedKeyboardRoute(keys: [], bundleIdentifier: nil)
  route.systemAction = "missionControl"
  file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = route
  #expect(try file.workflow(at: address).originalSystemAction == nil)
  file.migrateNativeCommands(layout: layout)
  let workflow = try file.workflow(at: address)
  #expect(workflow.originalSystemAction == nil && workflow.commands[0].legacyPayload != nil)
  #expect(workflow.importedKeyboardRoute == route)
}

@Test func `fresh system commands import as native rows without archives`() async throws {
  let source = Data(
    """
    [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[{"id":"target",\
    "name":"Workflow","commands":[{"systemCommand":{"kind":"missionControl","meta":{"id":"mission","name":"Mission",\
    "enabled":true}}},{"systemCommand":{"kind":"applicationWindows","meta":{"id":"windows","name":"Windows",\
    "enabled":true}}},{"systemCommand":{"kind":"showDesktop","meta":{"id":"desktop","name":"Desktop","enabled":true}}},\
    {"systemCommand":{"kind":"showNotificationCenter","meta":{"id":"center","name":"Center","enabled":false,\
    "delay":12}}},{"systemCommand":{"kind":"activateLastApplication","meta":{"id":"last","name":"Last",\
    "enabled":true}}},{"systemCommand":{"kind":"fillAllOpenWindows","meta":{"id":"fill","name":"Fill",\
    "enabled":true}}},{"systemCommand":{"kind":"minimizeAllOpenWindows","meta":{"id":"minimize","name":"Minimize",\
    "enabled":true}}}]}]}]}]
    """.utf8,
  )
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try source.write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let rows = try #require(preview.document.file?.workflow(at: address).commands)
  #expect(rows.count == 7)
  #expect(rows.allSatisfy { $0.legacyPayload == nil })
  #expect(rows[0].kind == "systemCommand" && rows[0].isEffectivelyEnabled)
  #expect(rows[0].content.commandMetadata?.name == "Mission")
  #expect(rows[1].content.commandMetadata?.id == "windows")
  #expect(rows[2].content.commandMetadata?.id == "desktop")
  #expect(!rows[3].isEffectivelyEnabled && rows[3].content.commandMetadata?.delay == 12)
  #expect(rows[4].content.commandMetadata?.id == "last")
  #expect(rows[5].editableWindowSystem?.kind == .fillAllOpenWindows)
  #expect(rows[6].editableWindowSystem?.kind == .minimizeAllOpenWindows)
}

@Test func `window system edits duplicates and disabled state survive reload`() async throws {
  let command = Command.WindowSystem(
    kind: .fillAllOpenWindows,
    meta: .init(delay: 12, id: "system", name: "Windows", isEnabled: false, variableName: "result"),
  )
  let row = ConfigurationDocument.CommandRow(
    id: "system", name: "Windows", isEnabled: false, kind: "systemCommand", content: .windowSystem(command),
    legacyPayload: .init(
      #"{"systemCommand":{"kind":"fillAllOpenWindows","meta":{"id":"system","name":"Windows","enabled":false}}}"#,
    ),
  )
  let snapshot = try EditorFixture.snapshot(commands: [row])
  let edited = try await ConfigurationWriter.prepareEdit(in: snapshot) {
    try $0.setWindowSystem(at: address, commandID: "system", kind: .minimizeAllOpenWindows)
  }
  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(edited.document.source, layout: layout)
  let native = try ConfigurationReader.parse(upgraded)
  let duplicated = try await ConfigurationWriter.prepareEdit(in: native) {
    try $0.duplicateCommand("system", at: address)
  }
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  try duplicated.document.source.write(to: url)

  let reloaded = try ConfigurationReader.load(from: url)
  let rows = try #require(try reloaded.file?.workflow(at: address).commands)
  #expect(rows.count == 2 && rows.allSatisfy { $0.legacyPayload == nil && !$0.isEffectivelyEnabled })
  #expect(rows.allSatisfy { $0.editableWindowSystem?.kind == .minimizeAllOpenWindows })
  #expect(rows.allSatisfy { $0.editableWindowSystem?.meta.delay == 12 })
  #expect(rows.allSatisfy { $0.editableWindowSystem?.meta.variableName == "result" })
}

@Test func `unknown native system fields remain unsupported and archived`() async throws {
  let source = Data(
    """
    [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[{"id":"target",\
    "name":"Workflow","commands":[{"systemCommand":{"kind":"missionControl","meta":{"id":"system","name":"System",\
    "enabled":true},"future":true}}]}]}]}]
    """.utf8,
  )
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try source.write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let row = try #require(preview.document.file?.workflow(at: address).commands.first)
  #expect(row.editableWindowSystem == nil)
  #expect(row.legacyPayload?.source.contains(#""future":true"#) == true)
}
