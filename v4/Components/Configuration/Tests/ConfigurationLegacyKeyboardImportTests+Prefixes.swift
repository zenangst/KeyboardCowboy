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

@MainActor @Test(arguments: ["match", "differentMenu", "differentVariable", "literal", "shadowed", "disabled"])
func `legacy script output can suggest but never activate a separate selection search`(
  _ scenario: String,
) async throws {
  let menu = scenario == "differentMenu" ? "Replace" : "Find"
  let output = scenario == "differentVariable" ? "$OTHER" : "$RESULT"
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
      {"menuBarCommand":{"meta":{"id":"menu","name":"","enabled":true},"tokens":[{"menuItem":{"name":"Edit"}},\#
  {"menuItem":{"name":"Find"}}]}},
      {"textCommand":{"kind":{"insertText":{"_0":{"input":"\#(output)","mode":"Instant","actions":[],\#
  "meta":{"id":"text","name":"","enabled":true}}}}}}]}
  ]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let before = try file.encoded()
  let hint = file.selectionSearchAlternative(
    at: .init(configurationID: "c", groupID: "g", workflowID: "script"),
    layout: layout,
  )
  #expect((hint?.contains("Native Find") == true) == (scenario == "match"))
  #expect(try file.encoded() == before)
  #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["script"] == nil)
}
