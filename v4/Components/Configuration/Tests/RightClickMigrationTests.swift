import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let pointerCommands = #"""
{"uiElementCommand":{"meta":{"id":"source","enabled":true,"name":"","delay":0},"predicates":[
{"id":"p","kind":"*","compare":{"equals":{}},"properties":["description"],"value":"Source"}]}},
{"mouseCommand":{"kind":{"click":{"_0":{"focused":{"_0":{"topLeading":{}}}}}},
"meta":{"id":"left","enabled":true,"name":"","delay":0}}},
{"mouseCommand":{"kind":{"rightClick":{"_0":{"focused":{"_0":{"topLeading":{}}}}}},
"meta":{"id":"first","enabled":true,"name":"","delay":0}}},
{"mouseCommand":{"kind":{"rightClick":{"_0":{"focused":{"_0":{"topLeading":{}}}}}},
"meta":{"id":"second","enabled":true,"name":"","delay":0}}},
{"uiElementCommand":{"meta":{"id":"a","enabled":true,"name":""},"predicates":[
{"id":"pa","kind":"*","compare":{"equals":{}},"properties":["title"],"value":"First"}]}},
{"uiElementCommand":{"meta":{"id":"b","enabled":true,"name":""},"predicates":[
{"id":"pb","kind":"*","compare":{"equals":{}},"properties":["title"],"value":"Second"}]}}
"""#

private let contextCommands = #"""
{"menuBarCommand":{"meta":{"id":"open","enabled":true,"name":"","delay":250},
"tokens":[{"menuItem":{"name":"View"}},{"menuItem":{"name":"Open"}}]}},
{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a"},{"key":"b"}]}}},
"meta":{"id":"keys","enabled":true,"name":"","delay":50}}},
{"mouseCommand":{"kind":{"rightClick":{"_0":{"focused":{"_0":{"center":{}}}}}},
"meta":{"id":"right","enabled":true,"name":"","delay":50}}},
{"uiElementCommand":{"meta":{"id":"item","enabled":true,"name":"","delay":500},"predicates":[
{"id":"pi","kind":"*","compare":{"equals":{}},"properties":["identifier"],"value":"item-id"}]}},
{"menuBarCommand":{"meta":{"id":"finish","enabled":true,"name":""},
"tokens":[{"menuItem":{"name":"View"}},{"menuItem":{"name":"Options"}},{"menuItem":{"name":"Finish"}}]}}
"""#

@MainActor @Test(arguments: [true, false])
func `right click chains reserve their trigger without publishing an executable prefix`(_ pointer: Bool) async throws {
  let source = #"""
  [{"id":"c","name":"C","groups":[{"id":"g","name":"G","workflows":[{
  "id":"w","name":"Chain","enabled":\#(pointer),"execution":"serial",
  "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a","modifiers":["@"]},{"key":"b"}]}},
  "commands":[\#(pointer ? pointerCommands : contextCommands)]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let file = try #require(draft.document.file)
  let workflow = file.configurations[0].groups[0].workflows[0]
  #expect(workflow.isEnabled == pointer)
  #expect(workflow.commands.map(\.id) == (pointer ? ["source", "left", "first", "second", "a", "b"] :
      ["open", "keys", "right", "item", "finish"]))
  let archived = workflow.commands.filter { $0.legacyPayload != nil }
  #expect(archived.map(\.id) == (pointer ? ["source", "a", "b"] : ["item"]))
  #expect(archived.allSatisfy { $0.migratedButton() != nil })
  #expect(workflow.migratedUIElements == nil && !file.executionSupport(for: workflow).isRunnable)
  var projected = workflow
  projected.isEnabled = true
  projected.commands = workflow.commands.map { $0.migratedButton() ?? $0 }
  #expect(!projected.executionSupport.isRunnable && !projected.hasPinnedUIChain)
  #expect(file.incompleteMigrationWorkflowIDs == ["w"])
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let plan = try ConfigurationWriter.NativePublication(importing: draft, layout: layout)
  let published = try #require(plan.document.file)
  let group = published.configurations[0].groups[0]
  #expect(group.workflows.isEmpty && published.requiresActivationReview)
  let claim = try #require(group.shortcutReservations?.first)
  #expect(claim.id == "w" && claim.isEnabled == pointer && claim.trigger.source == workflow.trigger?.source)
  #expect(plan.report.workflows.first?.commandIDs == workflow.commands.map(\.id))
  #expect(plan.report.workflows.first?.withheld == true)
}
