@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

struct LegacyWindowManagementRouteTests {
  @Test(arguments: [
    #"{"increaseSize":{"by":25,"direction":"top","padding":8,"constrainedToScreen":true}}"#,
    #"{"decreaseSize":{"by":100,"direction":"bottom","constrainedToScreen":true}}"#,
    #"{"fullscreen":{"padding":8}}"#,
  ])
  func `runnable window step cannot stand in for the repeating MouseDef-aware shortcut`(_ kind: String) async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let json = """
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","workflows":[{
      "id":"w","name":"Window","execution":"concurrent","commands":[{"windowManagementCommand":{
        "animationDuration":0,"kind":\(kind),"meta":{"id":"command","name":"Window","enabled":true}
      }}],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"u","modifiers":["$","fn"]}]}}
    }]}]}]
    """
    try Data(json.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let file = try #require(draft.document.file)
    let workflow = try #require(file.configurations.first?.groups.first?.workflows.first)
    guard case let .steps(steps) = workflow.executionSupport, steps.count == 1,
          case .windowManagement = steps[0]
    else {
      Issue.record("The saved command should remain runnable manually")
      return
    }

    let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(workflow.importedKeyboardRoute == nil)
    #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)[workflow.id] == nil)
  }
}
