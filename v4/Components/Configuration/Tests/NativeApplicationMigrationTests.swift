import ApplicationCatalog
import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let address = EditorFixture.target

@Test func `fresh application import is native and preserves launch options and metadata`() async throws {
  let source = Data(
    """
    [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[{"id":"target",\
    "name":"Workflow","commands":[{"applicationCommand":{"action":"open","application":{
    "bundleIdentifier":"com.example.App",\
    "bundleName":"Example","displayName":"Saved Example","path":"/Example.app"},"modifiers":["background",\
    "onlyIfNotRunning","waitForAppToLaunch"],"meta":{"id":"app","name":"Launch","enabled":true,"delay":12,\
    "notification":"capsule","variableName":"result"}}}]}]}]}]
    """.utf8,
  )
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try source.write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let row = try #require(preview.document.file?.workflow(at: address).commands.first)
  let command = try #require(row.editableApplicationCommand)
  #expect(row.kind == "applicationCommand" && row.legacyPayload == nil)
  #expect(command.application.displayName == "Saved Example")
  #expect(Set(command.modifiers) == [.background, .onlyIfNotRunning, .waitForAppToLaunch])
  #expect(command.meta.id == "app" && command.meta.name == "Launch")
  #expect(command.meta.delay == 12 && command.meta.notification == .capsule && command.meta.variableName == "result")
}

@Test func `native application upgrade preserves edits modifiers and metadata`() async throws {
  let application = ApplicationCatalog.Application(
    bundleIdentifier: "com.example.App", bundleName: "Example", displayName: "Example", path: "/Example.app",
  )
  var original = Command.Application(
    name: "Original", application: application, modifiers: [.background, .waitForAppToLaunch],
  )
  original.meta = .init(
    delay: 12, id: "app", name: "Original", isEnabled: false, notification: .capsule, variableName: "result",
  )
  let encoded = try JSONEncoder().encode(["applicationCommand": original])
  let archive = try LegacyJSON(#require(String(data: encoded, encoding: .utf8)))
  let row = ConfigurationDocument.CommandRow(
    id: "app", name: "App", isEnabled: false, kind: "applicationCommand", content: .application(original),
    legacyPayload: archive,
  )
  let snapshot = try EditorFixture.snapshot(commands: [row])
  let edited = try await ConfigurationWriter.prepareEdit(in: snapshot) {
    try $0.setOpenAppTarget(
      at: address, commandID: "app",
      application: .init(
        bundleIdentifier: "com.example.Edited", bundleName: "Edited", displayName: "Edited App", path: "/Edited.app",
      ),
    )
  }
  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(edited.document.source, layout: layout)
  let result = try #require(ConfigurationReader.parse(upgraded).file?.workflow(at: address).commands.first)
  let command = try #require(result.editableApplicationCommand)
  #expect(command.application.bundleIdentifier == "com.example.Edited")
  #expect(Set(command.modifiers) == [.background, .waitForAppToLaunch])
  #expect(command.meta.id == "app" && command.meta.name == "Original" && command.meta.delay == 12)
  #expect(command.meta.notification == .capsule && command.meta.variableName == "result")
  #expect(result.isEnabled == false && result.legacyPayload == nil)
}
