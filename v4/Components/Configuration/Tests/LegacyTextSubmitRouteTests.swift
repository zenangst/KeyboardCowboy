@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

struct LegacyTextSubmitRouteTests {
  @Test func `fresh import uses the saved text and shortcut rather than the workflow name`() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let id = UUID().uuidString
    let json = """
    [{"id":"profile","name":"Writing","groups":[{"id":"symbols","name":"Symbols","workflows":[{
      "id":"\(id)","name":"Ö","execution":"serial","commands":[
        {"textCommand":{"kind":{"insertText":{"_0":{"input":"λ → π","mode":"Typing","actions":[],
          "meta":{"id":"literal","name":"Insert","enabled":true}}}}}}
      ],"trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"m","modifiers":["^","~"]}]}}
    }]}]}]
    """
    try Data(json.utf8).write(to: url)
    let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
    #expect(preview.requiresSeparateActivationReview)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: preview.document)
    let file = try #require(approved.document.file)
    let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == [id])
    #expect(routes[id]?.keys.map(\.display) == ["^ ~ m"])
    let workflow = try #require(file.configurations.first?.groups.first?.workflows.first)
    guard case let .text(command) = workflow.commands.first?.content, case let .insertText(text) = command.kind else {
      Issue.record("Expected a text insertion")
      return
    }

    #expect(text.input == "λ → π")
  }

  @Test(arguments: ["serial", "concurrent"])
  func `text followed by an untargeted Return cannot migrate as a text-only action`(_ execution: String) async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let json = """
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","workflows":[{
      "id":"w","name":"Submit","execution":"\(execution)","commands":[
        {"textCommand":{"kind":{"insertText":{"_0":{"input":"fixture","mode":"Instant","actions":[],
          "meta":{"id":"text","name":"Text","enabled":true}}}}}},
        {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"id":"key","key":"↩"}]}}},
          "meta":{"id":"return","name":"Return","enabled":true}}}
      ],"trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"u","modifiers":["fn"]}]}}
    }]}]}]
    """
    try Data(json.utf8).write(to: url)
    let fresh = try #require(await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var retained = try #require(ConfigurationReader.parse(JSONEncoder().encode(fresh)).file)
    try retained.importOriginalKeyboardTriggers(in: "g", layout: layout)
    for file in [fresh, retained] {
      let row = try #require(file.configurations.first?.groups.first?.workflows.first)
      #expect(row.commands.filter(\.isEffectivelyEnabled).map(\.kind) == ["textCommand", "keyboardCommand"])
      #expect(row.importedKeyboardRoute == nil)
      #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)[row.id] == nil)
    }
  }
}
