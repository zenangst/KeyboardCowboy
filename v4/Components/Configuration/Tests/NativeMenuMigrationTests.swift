import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let address = ConfigurationWriter.WorkflowAddress(
  configurationID: "config",
  groupID: "group",
  workflowID: "target",
)

@Test func `fresh v3 menu import is native and previewable without an archive`() async throws {
  let source = Data(
    """
    [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[{"id":"target",\
    "name":"Workflow","commands":[{"menuBarCommand":{"meta":{"id":"menu","name":"Choose","enabled":true,\
    "delay":12,"notification":"capsule","variableName":"picked"},"tokens":[{"menuItem":{"name":"File"}},\
    {"menuItems":{"name":"Cafe","fallbackName":"Café"}}]}}]}]}]}]
    """.utf8,
  )
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try source.write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let rows = try #require(preview.document.file?.workflow(at: address).commands)
  let row = try #require(rows.first)
  let command = try #require(row.editableMenuBarCommand)
  #expect(row.kind == "menuBarCommand")
  #expect(row.legacyPayload == nil)
  #expect(command.meta.id == "menu" && command.meta.name == "Choose")
  #expect(command.meta.delay == 12 && command.meta.variableName == "picked")
  #expect(command.tokens == [.menuItem(name: "File"), .menuItems(name: "Cafe", fallbackName: "Café")])

  let edited = try await ConfigurationWriter.prepareEdit(in: preview.document) {
    try $0.setMenuBar(
      at: address, commandID: "menu",
      tokens: [.menuItem(name: "File"), .menuItems(name: "Coffee", fallbackName: "Coffeé")],
      application: nil,
    )
    try $0.duplicateCommand("menu", at: address)
    try $0.setCommandEnabled(false, commandID: $0.workflow(at: address).commands[1].id, at: address)
  }
  let editedRows = try #require(edited.document.file?.workflow(at: address).commands)
  #expect(editedRows.count == 2)
  #expect(editedRows.allSatisfy { $0.kind == "menuBarCommand" && $0.legacyPayload == nil })
  #expect(editedRows[0].editableMenuBarCommand?.tokens == [
    .menuItem(name: "File"), .menuItems(name: "Coffee", fallbackName: "Coffeé"),
  ])
  #expect(editedRows[1].isEffectivelyEnabled == false)
  let duplicateTokens = try #require(editedRows[1].editableMenuBarCommand?.tokens)
  guard case let .menuItems(_, fallback) = try #require(duplicateTokens.last) else {
    Issue.record("Expected the duplicated menu to retain its fallback title")
    return
  }

  #expect(fallback.utf8.elementsEqual("Coffeé".utf8))

  try saveAndReload(edited, initial: preview.document.source, matching: editedRows)
}

private func saveAndReload(
  _ edit: ConfigurationWriter.Edit, initial: Data, matching expectedRows: [ConfigurationDocument.CommandRow],
) throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  try initial.write(to: location.url)
  try ConfigurationWriter.save(edit, at: location)
  let document = try ConfigurationReader.parse(Data(contentsOf: location.url))
  let rows = try #require(document.file?.workflow(at: address).commands)
  #expect(rows.map(\.id) == expectedRows.map(\.id))
  #expect(rows.map(\.isEnabled) == expectedRows.map(\.isEnabled))
  #expect(rows.compactMap(\.editableMenuBarCommand).map(\.tokens) ==
    expectedRows.compactMap(\.editableMenuBarCommand).map(\.tokens))
}

@Test func `unknown native menu fields remain archived as unsupported`() async throws {
  let source = Data(
    """
    [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[{"id":"target",\
    "name":"Workflow","commands":[{"menuBarCommand":{"meta":{"id":"menu","name":"Menu","enabled":true},\
    "tokens":[{"menuItem":{"name":"File","future":123}}]}}]}]}]}]
    """.utf8,
  )
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try source.write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let row = try #require(preview.document.file?.workflow(at: address).commands.first)
  #expect(row.kind == "menuBarCommand")
  #expect(row.editableMenuBarCommand == nil)
  #expect(row.legacyPayload?.source.contains(#""future":123"#) == true)
}

@Test func `native upgrade uses edited menu data rather than the original v3 source`() async throws {
  let original = Command.MenuBar(
    tokens: [.menuItem(name: "File"), .menuItem(name: "Open")],
    meta: .init(id: "menu", name: "Original", isEnabled: false),
  )
  let archive = try LegacyJSON(
    String(data: JSONEncoder().encode(["menuBarCommand": original]), encoding: .utf8)!,
  )
  let row = ConfigurationDocument.CommandRow(
    id: "menu", name: "Menu", isEnabled: false, kind: "menuBarCommand",
    content: .menuBar(original), legacyPayload: archive,
  )
  let snapshot = try EditorFixture.snapshot(commands: [row])
  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let edited = try await ConfigurationWriter.prepareEdit(in: snapshot) {
    try $0.setMenuBar(
      at: address, commandID: "menu",
      tokens: [.menuItem(name: "File"), .menuItem(name: "Edited")],
      application: nil,
    )
  }

  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(edited.document.source, layout: layout)
  let upgradedRow = try #require(ConfigurationReader.parse(upgraded).file?.workflow(at: address).commands.first)
  let upgradedCommand = try #require(upgradedRow.editableMenuBarCommand)
  #expect(upgradedCommand.tokens == [.menuItem(name: "File"), .menuItem(name: "Edited")])
  #expect(upgradedCommand.meta.isEnabled == false)
  #expect(upgradedRow.legacyPayload == nil)
}
