import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@Test func `retained AX projection checks row identity role enablement and duplicate keys`() throws {
  let source = #"""
  {"uiElementCommand":{"meta":{"id":"ax","enabled":true,"name":"","delay":null},"predicates":[
  {"id":"p","kind":"*","compare":{"equals":{}},"properties":["description"],"value":" Exact "}]}}
  """#
  func row(_ json: String, id: String = "ax", enabled: Bool? = nil) -> ConfigurationDocument.CommandRow {
    .init(id: id, name: "", isEnabled: enabled, kind: "uiElementCommand",
          content: .unsupported, legacyPayload: .init(json))
  }
  let match = try #require(ConfigurationReader.retainedUIElement(row(source)))
  #expect(match.predicateID == nil && match.value == " Exact ")
  #expect(ConfigurationReader.retainedUIElement(row(source), role: .button) == nil)
  #expect(ConfigurationReader.retainedUIElement(row(source, id: "other")) == nil)
  #expect(ConfigurationReader.retainedUIElement(row(source, enabled: false)) == nil)
  let duplicate = source.replacingOccurrences(of: #""id":"p""#, with: #""id":"other","id":"p""#)
  #expect(ConfigurationReader.retainedUIElement(row(duplicate)) == nil)
}

private func importedMatch(_ scenario: String) async throws -> ConfigurationFile {
  let file = scenario == "file"
  let menu = scenario == "menu"
  let mode = scenario == "mode"
  let prefix = mode ? "" : #"""
  {"scriptCommand":{"kind":{"appleScript":{"variant":{"regular":{}}}},
  "source":{"path":{"_0":"/missing/inert.scpt"}},"meta":{"id":"file","enabled":\#(file),"name":""}}},
  {"menuBarCommand":{"meta":{"id":"menu","enabled":\#(menu),"name":""},"tokens":[{"menuItem":{"name":"View"}}]}},
  """#
  let suffix = mode ? #"""
  ,{"builtInCommand":{"kind":{"userMode":{"action":"disable","mode":{"id":"shared","name":"Mode","isEnabled":true}}},
  "meta":{"id":"disable","name":"Disable","enabled":true}}}
  """# : ""
  let source = #"""
  [{"id":"c","name":"C","userModes":[{"id":"shared","name":"Mode","isEnabled":true}],
  "groups":[{"id":"g","name":"G","workflows":[{"id":"w","name":"W",
  "execution":"\#(mode || scenario == "serial" ? "serial" : "concurrent")","commands":[
  \#(prefix)
  {"uiElementCommand":{"meta":{"id":"ax","enabled":true,"name":""},"predicates":[
  {"id":"p","kind":"\#(mode ? "staticText" : "*")","compare":{"equals":{}},
  "properties":["\#(mode ? "value" : "description")"],"value":" Exact "}]}}\#(suffix)
  ]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
  return try #require(draft.document.file)
}

@Test(arguments: ["file", "menu", "serial", "mode"])
func `wildcard promotion refuses extra effects and mode transitions`(_ scenario: String) async throws {
  let file = try await importedMatch(scenario)
  let workflow = file.configurations[0].groups[0].workflows[0]
  #expect(file.incompleteMigrationWorkflowIDs == ["w"])
  #expect(workflow.migratedUIElements == nil)
  #expect(file.executionSupport(for: workflow).isRunnable == (scenario == "serial"))
  if scenario == "mode" {
    #expect(file.legacyUserModeIDs["c"] == ["shared"])
    #expect(workflow.commands.last?.editableUserMode?.action == .disable)
    #expect(workflow.commands.allSatisfy { $0.legacyPayload == nil })
    let match = try #require(workflow.commands[0].editableUIElementButton)
    #expect(match.predicateID == "p" && match.value == " Exact " && match.role == .staticText)
    checkDisabledHandoffPadding(file)
  }
}

@MainActor @Test func `stored mode exit requires exact AX bytes and retains the edited row name`() async throws {
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
  var file = try await importedMatch("mode")
  let source = #"""
  {"uiElementCommand":{"meta":{"id":"ax","enabled":true,"name":""},"predicates":[
  {"id":"p","kind":"staticText","compare":{"equals":{}},"properties":["value"],"value":"e\u0301 "}]}}
  """#
  for archive in [source, source.replacingOccurrences(of: #"e\u0301"#, with: "é"),
                  source.replacingOccurrences(of: #""id":"p""#, with: #""id":"p","id":"p""#)] {
    let match = Command.UIElement(
      role: .staticText, property: .value, value: "e\u{301} ", meta: .init(id: "ax", name: ""),
    )
    try file.editWorkflow(at: address) {
      $0.commands[0] = .init(id: "ax", name: "Edited", isEnabled: true, kind: "uiElementCommand",
                             content: .uiElement(match), legacyPayload: .init(archive))
    }
    let data = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
    let saved = try JSONDecoder().decode(ConfigurationFile.self, from: data)
    let row = try saved.workflow(at: address).commands[0]
    #expect(row.name == "Edited" && saved.incompleteMigrationWorkflowIDs == ["w"])
    if archive.utf8.elementsEqual(source.utf8) {
      #expect(row.editableUIElementButton?.predicateID == "p")
      #expect(row.editableUIElementButton?.value.utf8.elementsEqual(match.value.utf8) == true)
    } else {
      #expect(row.legacyPayload?.source.utf8.elementsEqual(archive.utf8) == true)
    }
  }
}

@MainActor @Test func `opaque and fresh wildcard preserve the sole eligible effect through editing`() async throws {
  let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
  var file = try await importedMatch("valid")
  let workflow = try file.workflow(at: address)
  #expect(workflow.originalButton?.predicateID == "p")
  #expect(workflow.originalButton?.value == " Exact ")
  #expect(workflow.commands.allSatisfy { $0.legacyPayload == nil })
  #expect(!workflow.hasOnlyRepeatableCommands && workflow.importedKeyboardRoute == nil)
  let archive = #"""
  {"uiElementCommand":{"meta":{"id":"ax","enabled":true,"name":""},"predicates":[
  {"id":"p","kind":"*","compare":{"equals":{}},"properties":["description"],"value":" Exact "}]}}
  """#
  try file.editWorkflow(at: address) {
    $0.commands[2] = .init(
      id: "ax", name: "Edited", isEnabled: true, kind: "uiElementCommand",
      content: .unsupported, legacyPayload: .init(archive),
    )
  }
  let source = try file.encoded()
  let prior = try #require(try ConfigurationReader.parse(source).file)
  #expect(try prior.workflow(at: address).originalButton?.role == .wildcard)
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let data = try await ConfigurationWriter.prepareNativeUpgrade(source, layout: layout)
  var saved = try #require(try ConfigurationReader.parse(data).file)
  #expect(try saved.workflow(at: address).commands[2].name == "Edited")
  try saved.setUIElementButton(at: address, commandID: "ax", role: .wildcard, property: .description, value: " New ")
  let edited = try saved.workflow(at: address)
  #expect(edited.originalButton?.predicateID == "p" && edited.originalButton?.value == " New ")
  #expect(edited.commands.filter(\.isEffectivelyEnabled).map(\.id) == ["ax"])
  #expect(edited.executionSupport.literalInlineShellCommandIDsRequiringApproval.isEmpty)
  #expect(!edited.executionSupport.supportsKeyboardActivation && !edited.hasOnlyRepeatableCommands)
  #expect(saved.requiresActivationReview && saved.incompleteMigrationWorkflowIDs.isEmpty)
}
