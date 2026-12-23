import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let popupArchive = #"""
{"uiElementCommand":{"meta":{"id":"ax","enabled":false,"name":"Popup"},"predicates":[
{"id":"predicate","kind":"popUpButton","compare":{"equals":{}},"properties":["identifier"],"value":"e\u0301 "}]}}
"""#

private let popupWorkflow = #"""
[{"id":"c","name":"C","userModes":[{"id":"known","name":"Same","isEnabled":false}],
"groups":[{"id":"g","name":"G","workflows":[{"id":"w","name":"Mixed","execution":"concurrent",
"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"k","modifiers":["r@"]}]}},
"commands":[
{"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"echo old"}},"meta":{"id":"a","enabled":false,"name":""}}},
\#(popupArchive),
{"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"echo new"}},"meta":{"id":"b","enabled":true,"name":""}}},
{"builtInCommand":{"kind":{"userMode":{"action":"enable","mode":{"id":"known","name":"Same","isEnabled":false}}},
"meta":{"id":"on","name":"","enabled":true}}},
{"builtInCommand":{"kind":{"userMode":{"action":"disable","mode":{"id":"missing","name":"Same","isEnabled":false}}},
"meta":{"id":"off","name":"","enabled":false}}}]}]}]}]
"""#

@MainActor @Test(arguments: [true, false])
func `disabled popup converts without releasing the missing mode or its shortcut`(_ fresh: Bool) async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(popupWorkflow.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
  var file = try #require(draft.document.file)
  let original = file.configurations[0].groups[0].workflows[0]
  #expect(!file.executionSupport(for: original).isRunnable)
  #expect(file.executionSupport(for: original).literalInlineShellCommandIDsRequiringApproval.isEmpty)
  var archived = original
  let match = try #require(original.commands[1].editableUIElementButton)
  #expect(match.predicateID == "predicate" && match.value.utf8.elementsEqual("e\u{301} ".utf8))
  #expect(match.role == .popUpButton && match.property == .identifier && !match.meta.isEnabled)
  var previous = match
  previous.predicateID = nil
  archived.commands[1] = .init(
    id: "ax", name: "Edited", isEnabled: false, kind: "uiElementCommand", content: .uiElement(previous),
    legacyPayload: .init(popupArchive),
  )
  try checkPopupRefusals(archived)
  let plan: ConfigurationWriter.NativePublication
  if fresh {
    plan = try .init(importing: draft, layout: layout)
  } else {
    file.configurations[0].groups[0].workflows[0] = archived
    let source = try file.encoded()
    try source.write(to: url)
    let bytes = try await ConfigurationWriter.prepareNativeUpgrade(source, layout: layout)
    let upgraded = try #require(ConfigurationReader.parse(bytes).file)
    var expected = archived
    expected.commands[1] = .init(
      id: "ax", name: "Edited", isEnabled: false, kind: "uiElementCommand", content: .uiElement(match),
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    #expect(try encoder.encode(upgraded.configurations[0].groups[0].workflows[0]) == encoder.encode(expected))
    plan = try await .init(upgrading: url, layout: layout)
  }
  let report = try #require(plan.report.workflows.first)
  #expect(report.withheld && report.blockingCommandIDs == ["off"])
  #expect(report.commandIDs == ["a", "ax", "b", "on", "off"])
  #expect(plan.document.file?.requiresActivationReview == true)
  #expect(plan.document.file?.activationReview().workflowsRequiringInlineShellApproval.isEmpty == true)
  let group = try #require(plan.document.file?.configurations.first?.groups.first)
  #expect(group.workflows.isEmpty && group.shortcutReservations?.map(\.id) == ["w"])
  let binding = try #require(group.shortcutReservations?.first?.keyboardBinding)
  #expect(binding.shortcuts == [.init(key: "k", modifiers: [.rightCommand])])
}

private func checkPopupRefusals(_ workflow: ConfigurationDocument.Workflow) throws {
  try #require(workflow.importingDisabledCommands(modeIDs: ["known"]) != nil)
  #expect(workflow.importingDisabledCommands(modeIDs: ["known", "missing"]) == nil)
  for (from, to) in [
    (#""enabled":false"#, #""enabled":true"#), (#"e\u0301 "#, "é "),
    (#""id":"predicate""#, #""id":"predicate","id":"other""#), (#""equals":{}"#, #""hasSuffix":{}"#),
    (#""properties""#, #""future":true,"properties""#),
  ] {
    var changed = workflow
    changed.commands[1].legacyPayload = .init(popupArchive.replacingOccurrences(of: from, with: to))
    #expect(changed.importingDisabledCommands(modeIDs: ["known"]) == nil)
  }
  var reviewed = workflow
  reviewed.reviewedOriginalKeyCode = 1
  #expect(reviewed.importingDisabledCommands(modeIDs: ["known"]) == nil)
  var enabled = workflow
  let popup = workflow.commands[1]
  enabled.commands[1] = .init(
    id: popup.id, name: popup.name, isEnabled: true, kind: popup.kind, content: popup.content,
    legacyPayload: popup.legacyPayload,
  )
  #expect(enabled.importingDisabledCommands(modeIDs: ["known"]) == nil)
  var ambiguous = workflow
  let exit = try #require(workflow.commands[4].legacyPayload)
  ambiguous.commands[4].legacyPayload = .init(exit.source.replacingOccurrences(
    of: #""id":"missing""#, with: #""id":"known","id":"missing""#,
  ))
  #expect(ambiguous.importingDisabledCommands(modeIDs: ["known"]) == nil)
}
