@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

struct LegacyWindowManagementRouteTests {
  @Test(arguments: [
    (#"{"increaseSize":{"by":25,"direction":"top","padding":8,"constrainedToScreen":true}}"#, true),
    (#"{"decreaseSize":{"by":100,"direction":"bottom","constrainedToScreen":true}}"#, true),
    (#"{"decreaseSize":{"by":100,"direction":"bottomLeading","constrainedToScreen":true}}"#, false),
    (#"{"fullscreen":{"padding":8}}"#, true),
  ])
  func `native fullscreen and reviewed edge resizing preserve their keyboard action`(_ kind: String, _ canImport: Bool) async throws {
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
    #expect((file.legacyKeyboardRoutes(layout: layout, requireMarker: false)[workflow.id] != nil) == canImport)
    if !kind.contains("fullscreen") {
      #expect(workflow.importedKeyboardRoute == nil)
      if canImport {
        var copy = file
        try copy.importOriginalKeyboardTriggers(in: "g", layout: layout)
        copy.requiresActivationReview = false
        #expect(copy.approvedImportedKeyboardRoutes(layout: layout)["w"]?.dispatchesRepeat == true)
        copy.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = nil
        #expect(copy.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
      }
    }
  }
}
