import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let handoff = #"""
{"applicationCommand":{"action":"open","application":{"bundleIdentifier":"org.example.Destination",
"bundleName":"Fixture","displayName":"Fixture","path":"/Synthetic/Fixture.app"},
"meta":{"id":"launch","name":"","enabled":true}}},
{"uiElementCommand":{"meta":{"id":"ax","enabled":true,"name":"","delay":0},"predicates":[
{"id":"p","kind":"button","compare":{"equals":{}},"properties":["description"],"value":"Exact"}]}},
{"systemCommand":{"kind":"activateLastApplication","meta":{"id":"back","enabled":true,"name":""}}}
"""#

private let coordinate = #"""
{"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":""},
"tokens":[{"menuItem":{"name":"View"}},{"menuItem":{"name":"Options"}},{"menuItem":{"name":"Open"}}]}},
{"uiElementCommand":{"meta":{"id":"ax","enabled":true,"name":""},"predicates":[
{"id":"p","kind":"*","compare":{"equals":{}},"properties":["identifier"],"value":"exact-id"}]}},
{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a","modifiers":["@"]}]}}},
"meta":{"id":"key","enabled":true,"name":""}}},
\#(pointArchive)
"""#

private let pointArchive = #"""
{"mouseCommand":{"kind":{"click":{"_0":{"focused":{"_0":{"custom":{"x":-40,"y":20}}}}}},
"meta":{"id":"point","enabled":false,"name":"e\u0301 ","delay":0}}}
"""#

@MainActor @Test(arguments: [true, false])
func `disabled AX handoffs retain every step without publishing a partial plan`(_ launch: Bool) async throws {
  let source = #"""
  [{"id":"c","name":"C","groups":[{"id":"g","name":"G","rule":{"allowedBundleIdentifiers":["org.example.Source"]},
  "workflows":[{"id":"w","name":"Chain","disabled":true,"execution":"serial",
  "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a","modifiers":["@"]}]}},
  "commands":[\#(launch ? handoff : coordinate)]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let file = try #require(draft.document.file)
  let workflow = file.configurations[0].groups[0].workflows[0]
  let rows = workflow.commands
  #expect(!workflow.isEnabled && workflow.importedKeyboardRoute == nil)
  #expect(rows.map(\.id) == (launch ? ["launch", "ax", "back"] : ["menu", "ax", "key", "point"]))
  #expect(rows.allSatisfy { $0.legacyPayload == nil })
  let match = try #require(rows[1].editableUIElementButton)
  #expect(match.predicateID == "p" && match.value == (launch ? "Exact" : "exact-id"))
  #expect(workflow.migratedUIElements == nil && !workflow.executionSupport.isRunnable)
  var projected = workflow
  projected.isEnabled = true
  #expect(!projected.executionSupport.isRunnable && !projected.hasPinnedUIChain)
  if launch {
    var control = projected
    control.commands.remove(at: 1)
    #expect(control.executionSupport.isRunnable)
  } else {
    #expect(!rows[3].isEffectivelyEnabled && rows[3].editableMouseClick == nil)
    guard case let .mouse(mouse) = rows[3].content else { Issue.record("Expected the disabled point"); return }

    #expect(mouse.kind == .click(.focused(.custom(x: -40, y: 20))))
    try await verifyDisabledPoint(file)
    projected.commands.removeLast()
    #expect(!projected.executionSupport.isRunnable)
  }
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  var unverified = file
  unverified.configurations[0].groups[0].workflows = [projected]
  #expect(unverified.incompleteMigrationWorkflowIDs == ["w"])
  checkDisabledHandoffPadding(unverified)
  let withheld = try unverified.withholdingIncompleteWorkflows(layout: layout)
  #expect(withheld.configurations[0].groups[0].workflows.isEmpty)
  let plan = try ConfigurationWriter.NativePublication(importing: draft, layout: layout)
  let group = try #require(plan.document.file?.configurations.first?.groups.first)
  #expect(group.workflows.isEmpty && group.rule == nil && group.applicationRule == .allow(["org.example.Source"]))
  #expect(group.applicationRule == file.configurations[0].groups[0].applicationRule)
  let claim = try #require(group.shortcutReservations?.first)
  #expect(!claim.isEnabled && claim.id == workflow.id && claim.trigger == nil)
  #expect(claim.keyboardBinding?.shortcuts == [.init(key: "a", modifiers: [.leftCommand])])
  let entry = try #require(plan.report.workflows.first)
  #expect(entry.commandIDs == rows.map(\.id) && entry.withheld && entry.blockingCommandIDs == ["ax"])
}

func checkDisabledHandoffPadding(_ file: ConfigurationFile) {
  let workflow = file.configurations[0].groups[0].workflows[0]
  for index in 0 ... workflow.commands.count {
    var padded = workflow
    padded.commands.insert(.init(
      id: "skip", name: "Skip", isEnabled: false, kind: "keyboardSequence",
      content: .keyboardSequence(.init(keys: [.init(keyCode: 0)], meta: .init(id: "skip", isEnabled: false))),
    ), at: index)
    var copy = file
    copy.configurations[0].groups[0].workflows = [padded]
    let withheld = copy.incompleteMigrationWorkflowIDs
    #expect(padded.blockingCommandIDs(
      modeIDs: copy.legacyUserModeIDs["c"], counts: copy.workflowIDCounts, withheld: withheld,
    ) == ["ax"])
  }
}

@MainActor private func verifyDisabledPoint(_ file: ConfigurationFile) async throws {
  let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
  var stored = file
  try stored.editWorkflow(at: address) {
    $0.commands[3] = .init(id: "point", name: "Edited", isEnabled: false, kind: "mouseCommand",
                           content: .unsupported, legacyPayload: .init(pointArchive))
  }
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let data = try await ConfigurationWriter.prepareNativeUpgrade(stored.encoded(), layout: layout)
  var upgraded = try JSONDecoder().decode(ConfigurationFile.self, from: data)
  let workflow = try upgraded.workflow(at: address)
  let point = workflow.commands[3]
  #expect(point.legacyPayload == nil && point.name == "Edited" && point.isEnabled == false)
  guard case let .mouse(mouse) = point.content else { Issue.record("Expected a native point"); return }

  #expect(mouse.kind == .click(.focused(.custom(x: -40, y: 20))))
  #expect(!mouse.meta.isEnabled && mouse.meta.id == "point" && mouse.meta.delay == 0)
  #expect(mouse.meta.name.utf8.elementsEqual("e\u{301} ".utf8))
  #expect(!workflow.executionSupport.isRunnable && upgraded.incompleteMigrationWorkflowIDs == ["w"])
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try upgraded.setCommandEnabled(true, commandID: "point", at: address)
  }
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try upgraded.setWorkflowEnabled(true, at: address)
  }
  for (from, to) in [
    (#""x":-40"#, #""x":-40,"x":2"#), (#""y":20"#, #""y":20,"future":1"#),
    (#""enabled":false"#, #""enabled":true"#), (#""point""#, #""other""#), (#""click""#, #""rightClick""#),
  ] {
    var changed = try stored.workflow(at: address)
    changed.commands[3].legacyPayload = .init(pointArchive.replacingOccurrences(of: from, with: to))
    #expect(changed.importingDisabledCommands(modeIDs: []) == nil)
  }
  var stale = try file.workflow(at: address)
  stale.commands[3].legacyPayload = .init(pointArchive.replacingOccurrences(of: "-40", with: "40"))
  #expect(stale.importingDisabledCommands(modeIDs: []) == nil)
  var active = try stored.workflow(at: address)
  active.isEnabled = true
  #expect(active.importingDisabledCommands(modeIDs: []) == nil)
  var detached = upgraded
  try detached.editWorkflow(at: address) { $0.commands.remove(at: 1) }
  #expect(detached.incompleteMigrationWorkflowIDs == ["w"])
}

@Test(arguments: [false, true], [false, true])
func `standalone custom clicks cannot publish`(_ enabled: Bool, _ metadataEnabled: Bool) throws {
  let command = Command.Mouse(kind: .click(.focused(.custom(x: -40, y: 20))),
                              meta: .init(id: "point", isEnabled: metadataEnabled))
  let row = ConfigurationDocument.CommandRow(
    id: "point", name: "", isEnabled: enabled, kind: "mouseCommand", content: .mouse(command),
  )
  var file = try #require(EditorFixture.snapshot(commands: [row]).file)
  #expect(try ConfigurationReader.parse(file.encoded()).file != nil)
  #expect(file.incompleteMigrationWorkflowIDs == [EditorFixture.target.workflowID])
  file.schemaVersion = ConfigurationFile.nativeVersion
  let bytes = try file.encoded()
  #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(bytes) }
}
