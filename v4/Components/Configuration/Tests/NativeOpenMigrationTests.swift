import ApplicationCatalog
import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let address = EditorFixture.target
private let safari = ApplicationCatalog.Application(
  bundleIdentifier: "com.apple.Safari", bundleName: "Safari", displayName: "Saved Safari", path: "/Safari.app",
)

@Test func `fresh v3 Open import is native and editable without an archive`() async throws {
  let source = Data(
    """
    [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[{"id":"target",\
    "name":"Workflow","commands":[{"openCommand":{"path":"https://example.com/a%20file","reuseBrowserTab":true,\
    "application":{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Saved Safari",\
    "path":"/Safari.app"},"meta":{"id":"open","name":"Open","enabled":true,"delay":12,"notification":"capsule",\
    "variableName":"url"}}}]}]}]}]
    """.utf8,
  )
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try source.write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let row = try #require(preview.document.file?.workflow(at: address).commands.first)
  let command = try #require(row.editableOpenCommand)
  #expect(row.kind == "openCommand" && row.legacyPayload == nil)
  #expect(command.path == "https://example.com/a%20file")
  #expect(command.reuseBrowserTab == true && command.application == safari)
  #expect(command.meta.id == "open" && command.meta.name == "Open")
  #expect(command.meta.delay == 12 && command.meta.notification == .capsule && command.meta.variableName == "url")

  let edited = try await ConfigurationWriter.prepareEdit(in: preview.document) {
    try $0.setOpenCommand(
      at: address, commandID: "open", path: "https://example.com/edited", application: safari, reuseBrowserTab: false,
    )
  }
  let saved = try #require(edited.document.file?.workflow(at: address).commands.first)
  #expect(saved.legacyPayload == nil)
  #expect(saved.editableOpenCommand?.path == "https://example.com/edited")
  #expect(saved.editableOpenCommand?.reuseBrowserTab == false)
  #expect(saved.editableOpenCommand?.application == safari)
}

@Test func `native upgrade preserves edited Open rather than archived data`() async throws {
  let original = Command.Open(
    application: safari, path: "https://example.com/original", reuseBrowserTab: true,
    meta: .init(delay: 12, id: "open", name: "Original", notification: .capsule, variableName: "url"),
  )
  let archive = try LegacyJSON(String(data: JSONEncoder().encode(["openCommand": original]), encoding: .utf8)!)
  let row = ConfigurationDocument.CommandRow(
    id: "open", name: "Open", isEnabled: true, kind: "openCommand", content: .open(original), legacyPayload: archive,
  )
  let snapshot = try EditorFixture.snapshot(commands: [row])
  let edited = try await ConfigurationWriter.prepareEdit(in: snapshot) {
    try $0.setOpenCommand(
      at: address, commandID: "open", path: "https://example.com/edited", application: safari, reuseBrowserTab: false,
    )
  }
  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(edited.document.source, layout: layout)
  let saved = try #require(ConfigurationReader.parse(upgraded).file?.workflow(at: address).commands.first)
  let command = try #require(saved.editableOpenCommand)
  #expect(command.path == "https://example.com/edited")
  #expect(command.reuseBrowserTab == false && command.application == safari)
  #expect(command.meta.delay == 12 && command.meta.notification == .capsule && command.meta.variableName == "url")
  #expect(saved.legacyPayload == nil)
}

@Test func `Open upgrades keep the earlier output reference and block a missing producer`() async throws {
  let producer = ConfigurationDocument.CommandRow(
    id: "producer", name: "Producer", isEnabled: true, kind: "runShortcut",
    content: .shortcut(.init(shortcutIdentifier: "00000000-0000-0000-0000-000000000000",
                             meta: .init(id: "producer", variableName: "result"))),
  )
  let command = Command.Open(path: "$result/file", meta: .init(id: "open", name: "Open"))
  let data = try JSONEncoder().encode(["openCommand": command])
  let open = ConfigurationDocument.CommandRow(
    id: "open", name: "Open", isEnabled: true, kind: "openCommand",
    content: .open(command), legacyPayload: .init(try #require(String(data: data, encoding: .utf8))),
  )
  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  for rows in [[producer, open], [open]] {
    let snapshot = try EditorFixture.snapshot(commands: rows)
    let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(snapshot.source, layout: layout)
    let file = try #require(ConfigurationReader.parse(upgraded).file)
    let workflow = try file.workflow(at: address)
    let row = try #require(workflow.commands.last)
    #expect(row.editableOpenCommand?.path == "$result/file" && row.legacyPayload == nil)
    #expect(workflow.executionSupport.isRunnable == (rows.count == 2))
  }
}

@Test func `Custom schemes stay blocked until replaced with a supported destination`() throws {
  let path = "custom:example"
  let row = ConfigurationDocument.CommandRow(
    id: "open", name: "Open", isEnabled: true, kind: "openCommand",
    content: .open(.init(path: path, meta: .init(id: "open", name: "Open"))),
  )
  var file = try #require(EditorFixture.snapshot(commands: [row]).file)
  #expect(file.editableOpenCommand(at: address, commandID: row.id)?.path == path)
  #expect(try !file.workflow(at: address).executionSupport.isRunnable)
  try file.setOpenCommand(at: address, commandID: row.id, path: "https://example.invalid/", application: nil)
  #expect(try file.workflow(at: address).executionSupport.isRunnable)
}

@Test func `Open retains unknown fields in the archive`() async throws {
  let unknown = Data(
    """
    [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[{"id":"target",\
    "name":"Workflow","commands":[{"openCommand":{"path":"/tmp/file","future":true,\
    "meta":{"id":"open","name":"Open","enabled":true}}}]}]}]}]
    """.utf8,
  )
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try unknown.write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let unsupported = try #require(preview.document.file?.workflow(at: address).commands.first)
  #expect(unsupported.kind == "openCommand")
  #expect(unsupported.editableOpenCommand == nil)
  #expect(unsupported.legacyPayload?.source.contains(#""future":true"#) == true)
}
