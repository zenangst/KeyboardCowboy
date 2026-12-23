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
{"mouseCommand":{"kind":{"click":{"_0":{"focused":{"_0":{"custom":{"x":-40,"y":20}}}}}},
"meta":{"id":"point","enabled":false,"name":""}}}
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
  #expect(rows.filter { $0.legacyPayload != nil }.map(\.id) == (launch ? ["ax"] : ["ax", "point"]))
  #expect(workflow.migratedUIElements == nil && !workflow.executionSupport.isRunnable)
  var projected = workflow
  projected.isEnabled = true
  projected.commands[1] = try #require(rows[1].migratedButton())
  #expect(!projected.executionSupport.isRunnable && !projected.hasPinnedUIChain)
  if launch {
    projected.commands.remove(at: 1)
    #expect(projected.executionSupport.isRunnable)
  } else {
    #expect(!rows[3].isEffectivelyEnabled && rows[3].editableMouseClick == nil)
    guard case let .mouse(mouse) = rows[3].content else { Issue.record("Expected the disabled point"); return }

    #expect(mouse.kind == .click(.focused(.custom(x: -40, y: 20))))
    projected.commands.removeLast()
    #expect(!projected.executionSupport.isRunnable)
  }
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let plan = try ConfigurationWriter.NativePublication(importing: draft, layout: layout)
  let group = try #require(plan.document.file?.configurations.first?.groups.first)
  #expect(group.workflows.isEmpty && group.rule?.source == file.configurations[0].groups[0].rule?.source)
  let claim = try #require(group.shortcutReservations?.first)
  #expect(!claim.isEnabled && claim.id == workflow.id && claim.trigger.source == workflow.trigger?.source)
  #expect(plan.report.workflows.first?.commandIDs == rows.map(\.id))
  #expect(plan.report.workflows.first?.withheld == true)
}

@Test(arguments: [false, true])
func `removing a custom click archive cannot make it native`(_ enabled: Bool) throws {
  let command = Command.Mouse(kind: .click(.focused(.custom(x: -40, y: 20))), meta: .init(id: "point"))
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
