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
  #expect(workflow.commands.allSatisfy { $0.legacyPayload == nil })
  let targets = workflow.commands.compactMap(\.editableUIElementButton)
  #expect(targets.map(\.predicateID) == (pointer ? ["p", "pa", "pb"] : ["pi"]))
  #expect(targets.map(\.value) == (pointer ? ["Source", "First", "Second"] : ["item-id"]))
  if pointer {
    let source = try #require(workflow.commands[0].editableUIElementButton)
    #expect(source.predicateID == "p" && source.value == "Source" && source.meta.delay == 0)
    #expect(source.role == .wildcard && source.property == .description)
  }
  #expect(workflow.migratedUIElements == nil && !file.executionSupport(for: workflow).isRunnable)
  var projected = workflow
  projected.isEnabled = true
  #expect(!projected.executionSupport.isRunnable && !projected.hasPinnedUIChain)
  #expect(file.incompleteMigrationWorkflowIDs == ["w"])
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  if pointer { try await verifyStoredPrefix(file, layout: layout) }
  try verifyNativeHandoffRefusal(file, projected, layout: layout)
  let plan = try ConfigurationWriter.NativePublication(importing: draft, layout: layout)
  let published = try #require(plan.document.file)
  let group = published.configurations[0].groups[0]
  #expect(group.workflows.isEmpty && published.requiresActivationReview)
  let claim = try #require(group.shortcutReservations?.first)
  #expect(claim.id == "w" && claim.isEnabled == pointer && claim.trigger == nil)
  #expect(claim.keyboardBinding?.shortcuts == [.init(key: "a", modifiers: [.leftCommand]), .init(key: "b")])
  #expect(plan.report.workflows.first?.commandIDs == workflow.commands.map(\.id))
  #expect(plan.report.workflows.first?.withheld == true)
  #expect(plan.report.workflows.first?.blockingCommandIDs == (pointer ? ["a", "b"] : ["item"]))
}

private func verifyStoredPrefix(_ file: ConfigurationFile, layout: KeyCodeSystem.Layout.ShortcutLookup) async throws {
  var stored = file
  let archive = #"""
  {"uiElementCommand":{"meta":{"id":"source","enabled":true,"name":"","delay":0},"predicates":[
  {"id":"p","kind":"*","compare":{"equals":{}},"properties":["description"],"value":"e\u0301 "}]}}
  """#
  stored.configurations[0].groups[0].workflows[0].commands[0] = .init(
    id: "source", name: "Edited", isEnabled: true, kind: "uiElementCommand",
    content: .unsupported, legacyPayload: .init(archive),
  )
  let title = archive.replacingOccurrences(of: "source", with: "a")
    .replacingOccurrences(of: "description", with: "title")
    .replacingOccurrences(of: #""p""#, with: #""pa""#)
  stored.configurations[0].groups[0].workflows[0].commands[4] = .init(
    id: "a", name: "Edited title", isEnabled: true, kind: "uiElementCommand",
    content: .unsupported, legacyPayload: .init(title),
  )
  let data = try await ConfigurationWriter.prepareNativeUpgrade(stored.encoded(), layout: layout)
  let upgraded = try JSONDecoder().decode(ConfigurationFile.self, from: data)
  let first = upgraded.configurations[0].groups[0].workflows[0].commands[0]
  #expect(first.name == "Edited" && first.editableUIElementButton?.predicateID == "p")
  #expect(first.editableUIElementButton?.value.utf8.elementsEqual("e\u{301} ".utf8) == true)
  let target = upgraded.configurations[0].groups[0].workflows[0].commands[4]
  #expect(target.name == "Edited title" && target.legacyPayload == nil)
  #expect(target.editableUIElementButton?.predicateID == "pa" && target.editableUIElementButton?.property == .title)
  #expect(target.editableUIElementButton?.value.utf8.elementsEqual("e\u{301} ".utf8) == true)
  #expect(upgraded.incompleteMigrationWorkflowIDs == ["w"])
}

private func verifyNativeHandoffRefusal(
  _ file: ConfigurationFile, _ projected: ConfigurationDocument.Workflow, layout: KeyCodeSystem.Layout.ShortcutLookup,
) throws {
  var native = file
  native.configurations[0].groups[0].workflows = [projected]
  #expect(native.incompleteMigrationWorkflowIDs == ["w"])
  let pending = try native.withholdingIncompleteWorkflows(layout: layout)
  let group = pending.configurations[0].groups[0]
  #expect(group.workflows.isEmpty && group.shortcutReservations?.map(\.id) == ["w"])
  var bypass = pending
  var row = projected
  row.trigger = nil
  row.keyboardBinding = group.shortcutReservations?.first?.keyboardBinding
  bypass.configurations[0].groups[0].shortcutReservations = nil
  bypass.configurations[0].groups[0].workflows = [row]
  #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(bypass.encoded()) }
  bypass.configurations[0].groups[0].workflows[0].commands.removeAll {
    if case let .mouse(mouse) = $0.content, case .rightClick = mouse.kind { return true }
    return false
  }
  #expect(try ConfigurationReader.parse(bypass.encoded()).file != nil)
}
