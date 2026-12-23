import Commands
@testable import Configuration
import Foundation
import Testing

@Test func `native peek remains editable before it has a shortcut`() throws {
  let fixture = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../../Scripts/Fixtures/SavedAppActivationWorkflow.json")
  var file = try #require(ConfigurationReader.load(from: fixture).file)
  let address = ConfigurationWriter.WorkflowAddress(
    configurationID: "app-activation-fixture", groupID: "app-activation", workflowID: "open-calculator",
  )
  let peek = Command.Application(id: "peek", name: "Peek", action: .peek, application: .init(
    bundleIdentifier: "com.apple.calculator", bundleName: "Calculator", path: "",
  ))
  try file.editWorkflow(at: address) {
    $0.keyboardActivation = nil
    $0.commands = [.init(
      id: "peek", name: "Peek", isEnabled: true, kind: "applicationCommand", content: .application(peek),
    )]
  }

  #expect(file.editableKeyboardPeek(at: address, commandID: "peek")?.application == peek.application)
  try file.setKeyboardPeek(
    at: address, commandID: "peek",
    application: .init(bundleIdentifier: "com.apple.TextEdit", bundleName: "TextEdit", path: ""),
    modifiers: [.onlyIfNotRunning],
  )
  let edited = try file.workflow(at: address)
  #expect(edited.keyboardActivation == nil)
  #expect(edited.keyboardPeek?.application.bundleIdentifier == "com.apple.TextEdit")
  #expect(edited.needsConsumingPeekShortcut)
}
