@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

struct LegacyTextSubmitRouteTests {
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
