import Carbon
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@MainActor @Test func `limited text owner leaves scoped prefixes alone and does not import playback`() async throws {
  let path = #"{"shortcuts":[{"key":"⎋","modifiers":["fn"]},{"key":"n","modifiers":["fn"]}]}"#
  let source = #"""
  [{"id":"c","name":"Fixture","groups":[{"id":"g","name":"Global","workflows":[
    {"id":"leaf","name":"Playback","execution":"concurrent","trigger":{"keyboardShortcuts":\#(path)},
     "commands":[{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"⎋",\#
  "modifiers":["fn"]},{"key":"n","modifiers":["fn"]}]}}},"meta":{"id":"keys","name":"","enabled":true}}}]},
    {"id":"owner","name":"Text","execution":"concurrent","trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
  "shortcuts":[{"key":"⎋","modifiers":["fn"]},{"key":"i","modifiers":["fn"]}]}},
     "commands":[{"textCommand":{"kind":{"insertText":{"_0":{"input":"sample","mode":"Instant","actions":[],\#
  "meta":{"id":"text","name":"","enabled":true}}}}}}]}
  ]},{"id":"s","name":"Scoped","rule":{"allowedBundleIdentifiers":["example.app"]},"workflows":[
    {"id":"local","name":"Local","execution":"serial","trigger":{"keyboardShortcuts":\#(path)},
     "commands":[{"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"fixture"}},\#
  "meta":{"id":"script","name":"","enabled":true}}}]}
  ]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let owner = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "owner")
  let leaf = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "leaf")
  #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) { try file.previewOriginalKeyboardTrigger(
    at: leaf,
    layout: layout,
  ) }
  var staged = try file.previewUnreservedTextOwner(at: owner, layout: layout)
  #expect(staged.requiresActivationReview)
  #expect(try staged.workflow(at: leaf).importedKeyboardRoute == nil)
  try staged.importOriginalKeyboardTrigger(at: leaf, layout: layout)
  staged.requiresActivationReview = false
  var reserved = false
  let routes = staged.approvedImportedKeyboardRoutes(layout: layout) { rule in
    if rule.workflowID == "owner", rule.allowedBundleIdentifiers == ["example.app"],
       !rule.isAvailable { reserved = true }
  }
  #expect(reserved)
  #expect(routes["owner"]?.excludedBundleIdentifiers == ["example.app"])
  #expect(routes["leaf"]?.excludedBundleIdentifiers == ["example.app"])
  #expect(routes["local"] == nil)
}

private let prefixImportSource = #"""
[{"id":"c","name":"Fixture","groups":[
  {"id":"owners","name":"Owners","workflows":[
    {"id":"owner","name":"Folder","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},\#
{"key":"f"},{"key":"a"}]}},
     "commands":[{"openCommand":{"path":"/","meta":{"id":"folder","name":"Folder","enabled":true}}}]}]},
  {"id":"leaves","name":"Leaves","workflows":[
    {"id":"leaf","name":"Dismiss","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"n","modifiers":["fn"]},{"key":"d","modifiers":["fn"]}]}},
     "commands":[{"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"#!/bin/zsh\nexec \#
\"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run system.notifications.dismiss"}},\#
"meta":{"id":"bridge","name":"Dismiss","enabled":true}}}]}]}
]}]
"""#

@Test func `selected application script is excluded without hiding genuine shell proposals`() {
  let after: Set<String> = ["selected", "peer", "baseline"]
  let baseline: Set<String> = ["baseline"]
  #expect(ConfigurationFile.additionalShellProposalIDs(
    after: after,
    baseline: baseline,
    selectedID: "selected",
    selectedIsApplicationScript: true,
  ) == ["peer"])
  #expect(ConfigurationFile.additionalShellProposalIDs(
    after: after,
    baseline: baseline,
    selectedID: "selected",
    selectedIsApplicationScript: false,
  ) == ["selected", "peer"])
}

@MainActor @Test(arguments: [false, true])
func `individual imports require a runnable prefix and preserve unrelated shell proposals`(pending: Bool) async throws {
  let source = prefixImportSource
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let leaf = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "leaves", workflowID: "leaf")
  let owner = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "owners", workflowID: "owner")
  file.requiresActivationReview = pending
  let before = try file.encoded()
  let proposals = file.legacyKeyboardRoutes(layout: layout, requireMarker: false)
  #expect(Set(proposals.keys) == ["owner", "leaf"])
  for address in [leaf, owner] {
    var attempt = file
    #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
      try attempt.importOriginalKeyboardTrigger(at: address, layout: layout)
    }
    #expect(try attempt.encoded() == before)
  }
  #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
    try file.previewOriginalKeyboardTrigger(at: leaf, layout: layout)
  }
  let hint = try #require(file.keyboardPrefixReviewHint(at: leaf, layout: layout))
  #expect(hint.contains("Folder") && hint.contains("Owners"))
  #expect(try file.encoded() == before)
  let preview = try file.previewOriginalKeyboardTrigger(at: owner, layout: layout)
  #expect(try file.encoded() == before)
  #expect(preview.newShellProposals.map(\.workflowID) == ["leaf"])
  #expect(preview.newShellProposals.first?.group == "Leaves")
  #expect(preview.newShellProposals.first?.name == "Dismiss")
  #expect(preview.file.requiresActivationReview)
  #expect(try preview.file.workflow(at: leaf).importedKeyboardRoute == nil)
  #expect(preview.file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  file = preview.file
  file.requiresActivationReview = false
  #expect(file.keyboardPrefixReviewHint(at: leaf, layout: layout) == nil)
  #expect(Set(file.approvedImportedKeyboardRoutes(layout: layout).keys) == ["owner"])
  #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)["leaf"] == preview
    .newShellProposals.first?.route)
  #expect(Set(file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true).keys) == ["leaf"])
  file.requiresActivationReview = pending
  try file.importOriginalKeyboardTrigger(at: leaf, layout: layout)
  #expect(file.requiresActivationReview && file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(file.encoded()))
  let active = try #require(approved.document.file)
  #expect(active.approvedImportedKeyboardRoutes(layout: layout) == proposals)
  #expect(active.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true).isEmpty)
  #expect(active.activationReview().workflowsRequiringInlineShellApproval.map(\.id).contains("leaf"))
}

private func selectionSearchSource(_ scenario: String) -> String {
  let menu = scenario == "differentMenu" ? "Replace" : "Find"
  let output = scenario == "differentVariable" ? "$OTHER" : "$RESULT"
  let collision = scenario == "overwritten" || scenario == "keyboardCollision"
  let middle = collision ? "RESULT" : "OTHER"
  let metadata = collision || scenario == "unrelatedOutput" ? ",\"variableName\":\"\(middle)\"" : ""
  let step = scenario.hasPrefix("keyboard") ? #"""
  {"keyboardCommand":{"meta":{"id":"keys","name":"","enabled":true\#(metadata)},
  "kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"id":"key","key":"f","modifiers":["@"]}]}}}}}
  """# : #"""
  {"menuBarCommand":{"meta":{"id":"menu","name":"","enabled":true\#(metadata)},
  "tokens":[{"menuItem":{"name":"Edit"}},{"menuItem":{"name":"Find"}}]}}
  """#
  let input = scenario == "literal" ? "literal" : "$SELECTED_TEXT"
  let key = scenario == "shadowed" ? "p" : "f"
  let source = #"""
  [{"id":"c","name":"Fixture","groups":[{"id":"g","name":"Scoped","rule":{"allowedBundleIdentifiers":["example.app"]},\#
  "workflows":[
    {"id":"native","name":"Native Find","execution":"concurrent","enabled":\#(scenario != "disabled"),
     "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"\#(key)","modifiers":["^"]}]}},
     "commands":[{"menuBarCommand":{"meta":{"id":"find","name":"","enabled":true},\#
  "tokens":[{"menuItem":{"name":"Edit"}},{"menuItem":{"name":"\#(menu)"}}]}},
      {"textCommand":{"kind":{"insertText":{"_0":{"input":"\#(input)","mode":"Instant","actions":[],\#
  "meta":{"id":"selection","name":"","enabled":true}}}}}}]},
    {"id":"script","name":"Script","execution":"serial","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"p",\#
  "modifiers":["^"]}]}},
     "commands":[{"scriptCommand":{"kind":{"shellScript":{}},"meta":{"id":"source","enabled":true,"name":"",\#
  "variableName":"RESULT"},"source":{"inline":{"_0":"fixture $SELECTED_TEXT"}}}},
      \#(step),
      {"textCommand":{"kind":{"insertText":{"_0":{"input":"\#(output)","mode":"Instant","actions":[],\#
  "meta":{"id":"text","name":"","enabled":true}}}}}}]}
  ]}]}]
  """#
  return source
}

@MainActor @Test(arguments: ["match", "differentMenu", "differentVariable", "literal", "shadowed", "disabled",
                             "overwritten", "unrelatedOutput", "keyboardCollision", "keyboard"])
func `legacy script output can suggest but never activate a separate selection search`(
  _ scenario: String,
) async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(selectionSearchSource(scenario).utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let file = try #require(draft.document.file)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let before = try file.encoded()
  let producer = file.configurations[0].groups[0].workflows[1].commands[0]
  let collision = scenario == "overwritten" || scenario == "keyboardCollision"
  #expect((producer.legacyPayload == nil) == (!collision && scenario != "differentVariable"))
  if collision { try await verifyOverwrittenOutput(draft, stored: before, layout: layout) }
  if scenario == "match" || scenario == "keyboard" {
    guard case let .selectionProducer(script, consumer) = producer.content else {
      Issue.record("Missing native selection dependency")
      return
    }

    #expect(consumer == "text" && script.meta.variableName == "RESULT")
    #expect(script.source == .inline("fixture $SELECTED_TEXT") && producer.inlineShellRevision == nil)
    #expect(file.incompleteMigrationWorkflowIDs.contains("script"))
  }
  let hint = file.selectionSearchAlternative(
    at: .init(configurationID: "c", groupID: "g", workflowID: "script"),
    layout: layout,
  )
  #expect((hint?.contains("Native Find") == true) == ["match", "unrelatedOutput"].contains(scenario))
  #expect(try file.encoded() == before)
  #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["script"] == nil)
}

private func verifyOverwrittenOutput(
  _ draft: ConfigurationWriter.LegacyImport, stored: Data, layout: KeyCodeSystem.Layout.ShortcutLookup,
) async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try stored.write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(stored, layout: layout)
  let file = try JSONDecoder().decode(ConfigurationFile.self, from: upgraded)
  let rows = try #require(draft.document.file?.configurations[0].groups[0].workflows[1].commands)
  let blockers = rows[1].id == "keys" ? ["source", "keys"] : ["source"]
  let upgradedRows = file.configurations[0].groups[0].workflows[1].commands
  #expect(upgradedRows.map(\.id) == rows.map(\.id))
  if rows[1].id == "keys" {
    var native = file
    let keys = ConfigurationDocument.CommandRow(
      id: "keys", name: "", isEnabled: true, kind: "keyboardSequence",
      content: .keyboardSequence(.init(keys: [.init(keyCode: 3, modifiers: [.command])],
                                       meta: .init(id: "keys", name: "", variableName: "RESULT"))),
    )
    native.configurations[0].groups[0].workflows[1].commands[1] = keys
    let data = try await ConfigurationWriter.prepareNativeUpgrade(native.encoded(), layout: layout)
    let result = try JSONDecoder().decode(ConfigurationFile.self, from: data)
    let chain = result.configurations[0].groups[0].workflows[1].commands
    #expect(chain[1].isNativeKeyboardOutput && chain[1].content.commandMetadata?.variableName == "RESULT")
    let source = try #require(rows[0].legacyPayload)
    #expect(chain[0].legacyPayload?.source.utf8.elementsEqual(source.source.utf8) == true)
    #expect(chain[0].inlineShellRevision == nil && chain[0].keyboardScriptDigest == nil)
  }
  for (original, row) in zip(rows, upgradedRows) where blockers.contains(original.id) {
    let archive = try #require(original.legacyPayload)
    #expect(row.legacyPayload?.source.utf8.elementsEqual(archive.source.utf8) == true)
    #expect(original.inlineShellRevision == nil && original.keyboardScriptDigest == nil)
    #expect(row.inlineShellRevision == nil && row.keyboardScriptDigest == nil)
  }
  let imported = try ConfigurationWriter.NativePublication(importing: draft, layout: layout)
  let saved = try await ConfigurationWriter.NativePublication(upgrading: url, layout: layout)
  for plan in [imported, saved] {
    let entry = try #require(plan.report.workflows.first { $0.workflowID == "script" })
    #expect(entry.withheld && entry.blockingCommandIDs == blockers)
    #expect(entry.commandIDs == ["source", rows[1].id, "text"])
    let group = try #require(plan.document.file?.configurations[0].groups.first)
    #expect(!group.workflows.contains { $0.id == "script" })
    let reservation = try #require(group.shortcutReservations?.first { $0.id == "script" })
    #expect(reservation.keyboardBinding?.shortcuts == [.init(key: "p", modifiers: [.leftControl])])
  }
}
