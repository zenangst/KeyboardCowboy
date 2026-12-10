import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import ServiceApp
import Testing

@MainActor
@Test func `legacy fullscreen records the native fill action`() async throws {
  let source = """
  [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","workflows":[{
    "id":"w","name":"Fullscreen","execution":"concurrent",
    "commands":[{"windowManagementCommand":{
      "animationDuration":0,"kind":{"fullscreen":{"padding":12}},
      "meta":{"id":"command","name":"Fullscreen","enabled":true}
    }}],
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"u","modifiers":["$","fn"]}]}}
  }]}]}]
  """
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  try Data(source.utf8).write(to: url)
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
  var imported = try #require(draft.document.file)
  try imported.importOriginalKeyboardTriggers(in: "g", layout: .current())
  imported.requiresActivationReview = false
  let document = try ConfigurationReader.parse(imported.encoded())
  let file = try #require(document.file)
  #expect(try file.legacyKeyboardRoutes(layout: .current(), requireMarker: false)["w"] != nil)

  var dispatched: [Command.WindowManagement.Kind] = []
  let runner = ServiceRunner(frontmostApplication: { nil }, hasAccessibility: { true }, recordAction: { action in
    guard case let .management(kind) = action else { Issue.record("Unexpected non-window action"); return }

    dispatched.append(kind)
  }, openEditor: { Issue.record("Unexpected editor launch") })
  defer { runner.stop() }
  runner.loadConfiguration(document)
  #expect(try await runner.run("w") == .succeeded)
  #expect(dispatched == [.fullscreen(padding: 12)])
}
