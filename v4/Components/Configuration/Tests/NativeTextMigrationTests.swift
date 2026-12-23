import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let address = EditorFixture.target

@Test func `fresh v3 Text import is native and preserves literal text`() async throws {
  let source = Data(
    """
    [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[{"id":"target",\
    "name":"Workflow","commands":[{"textCommand":{"kind":{"insertText":{"_0":{"input":"Café $input",\
    "mode":"Typing","actions":["insertEnter"],"meta":{"delay":12,"id":"text","name":"Text","enabled":true,\
    "notification":"capsule","variableName":"output"}}}}}}]}]}]}]
    """.utf8,
  )
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try source.write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let row = try #require(preview.document.file?.workflow(at: address).commands.first)
  let insertion = try #require(row.editableTextInsertion)
  #expect(row.kind == "textCommand" && row.legacyPayload == nil)
  #expect(insertion.input.utf8.elementsEqual("Café $input".utf8))
  #expect(insertion.mode == .typing && insertion.actions == [.insertEnter])
  #expect(insertion.meta.id == "text" && insertion.meta.name == "Text")
  #expect(insertion.meta.delay == 12 && insertion.meta.notification == .capsule)
  #expect(insertion.meta.variableName == "output")

  let edited = try await ConfigurationWriter.prepareEdit(in: preview.document) {
    try $0.setCommandText(at: address, commandID: row.id, input: "Café $input", mode: .paste, actions: [])
    try $0.duplicateCommand(row.id, at: address)
    try $0.setCommandEnabled(false, commandID: $0.workflow(at: address).commands[1].id, at: address)
  }
  let rows = try #require(edited.document.file?.workflow(at: address).commands)
  #expect(rows.count == 2 && rows.allSatisfy { $0.legacyPayload == nil })
  #expect(rows[0].editableTextInsertion?.input.utf8.elementsEqual("Café $input".utf8) == true)
  #expect(rows[0].editableTextInsertion?.mode == .paste)
  #expect(rows[1].isEnabled == false)
  #expect(rows[1].editableTextInsertion?.input == "Café $input")

  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  try preview.document.source.write(to: location.url)
  try ConfigurationWriter.save(edited, at: location)
  let reloaded = try ConfigurationReader.load(from: location.url)
  let savedRows = try #require(reloaded.file?.workflow(at: address).commands)
  #expect(savedRows.map(\.isEnabled) == [true, false])
  #expect(savedRows.compactMap(\.editableTextInsertion).map(\.input) == ["Café $input", "Café $input"])
}

@Test func `native Text upgrade preserves edited content and disabled metadata`() async throws {
  let insertion = Command.Text.Insertion(
    input: "Café $input", mode: .instant, actions: [.insertEnter],
    meta: .init(delay: 0.5, id: "text", name: "Original", isEnabled: false, notification: .capsule),
  )
  let archiveData = try JSONEncoder().encode(["textCommand": Command.Text(kind: .insertText(insertion))])
  let archive = try #require(String(data: archiveData, encoding: .utf8))
  let row = ConfigurationDocument.CommandRow(
    id: "text", name: "Text", isEnabled: false, kind: "textCommand",
    content: .text(.init(kind: .insertText(insertion))), legacyPayload: .init(archive),
  )
  let snapshot = try EditorFixture.snapshot(commands: [row])
  let edited = try await ConfigurationWriter.prepareEdit(in: snapshot) {
    try $0.setCommandText(at: address, commandID: "text", input: "Café $input", mode: .instant, actions: [.insertEnter])
  }
  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(edited.document.source, layout: layout)
  let saved = try #require(ConfigurationReader.parse(upgraded).file?.workflow(at: address).commands.first)
  let result = try #require(saved.editableTextInsertion)
  #expect(result.input.utf8.elementsEqual("Café $input".utf8))
  #expect(result.mode == .instant && result.actions == [.insertEnter])
  #expect(result.meta.isEnabled == false && result.meta.delay == 0.5 && result.meta.notification == .capsule)
  #expect(saved.isEnabled == false && saved.legacyPayload == nil)
}
