@testable import Configuration
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Testing

@Test func `held shortcut review stages only the selected family and requires activation`() async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  func row(_ root: String, _ key: String) -> String {
    """
    {"id":"\(key)","name":"Show \(key)","execution":"serial","commands":[{"menuBarCommand":{
      "meta":{"enabled":true,"id":"command-\(key)","name":""},"tokens":[{"menuItem":{"name":"View"}},\
    {"menuItem":{"name":"Show"}}]
    }}],"trigger":{"keyboardShortcuts":{"holdDuration":0.1,"allowRepeat":false,"shortcuts":[{"key":"\(root)"},\
    {"key":"\(key)"}]}}}
    """
  }
  let json = """
  [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["org.example.App"]},
  "workflows":[\(row("a", "b")),\(row("a", "c")),\(row("d", "e"))]}]}]
  """
  try Data(json.utf8).write(to: url)
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
  var file = try #require(draft.document.file)
  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  for index in 0 ... 2 { file.configurations[0].groups[0].workflows[index].importedKeyboardRoute = nil }
  let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "b")
  #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
    try file.importOriginalKeyboardTrigger(at: address, layout: layout)
  }
  let preview = try file.previewHeldShortcutFamily(at: address, layout: layout)
  #expect(preview.shortcuts == ["a → b — Show b", "a → c — Show c"])
  #expect(preview.file.requiresActivationReview && preview.file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  #expect(preview.file.configurations[0].groups[0].workflows[2].importedKeyboardRoute == nil)
  let approved = try await ConfigurationWriter
    .prepareActivationApproval(in: ConfigurationReader.parse(preview.file.encoded()))
  let reviewed = try #require(approved.document.file)
  #expect(Set(reviewed.approvedImportedKeyboardRoutes(layout: layout).keys) == ["b", "c"])
  for index in 0 ... 1 {
    var partial = reviewed
    partial.configurations[0].groups[0].workflows[index].importedKeyboardRoute = nil
    #expect(partial.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let sibling = reviewed.configurations[0].groups[0].workflows[1 - index]
    partial.configurations[0].groups[0].workflows[index].importedKeyboardRoute = sibling.importedKeyboardRoute
    #expect(partial.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  }
  #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
    try reviewed.previewHeldShortcutFamily(at: address, layout: layout)
  }
}

@Test(arguments: [false, true])
func `physical layout conversion preserves the archive and rejects a competing menu`(_ conflict: Bool) async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  func menu(_ id: String, _ key: String) -> String {
    """
    {"id":"\(id)","name":"\(id)","execution":"concurrent","commands":[{"menuBarCommand":{
      "meta":{"enabled":true,"id":"command-\(id)","name":""},"tokens":[{"menuItem":{"name":"View"}},\
    {"menuItem":{"name":"Show"}}]
    }}],"trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"\(key)","modifiers":["r@"]}]}}}
    """
  }
  let json = """
  [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["org.example.App"]},
  "workflows":[\(menu("first", "¨")),\(menu("other", conflict ? "]" : "p"))]}]}]
  """
  try Data(json.utf8).write(to: url)
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let file = try #require(draft.document.file)
  let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "first")
  let sourceID = "com.apple.keylayout.Swedish"
  let source = try await KeyCodeSystem.Layout(inputSourceID: sourceID).legacyShortcutLookup()
  let target = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let preview = try file.previewLayoutConversion(at: address, sourceID: sourceID, source: source, target: target)
  #expect(preview.conversion.code == 30 && preview.conversion.destination == "]")
  if conflict {
    #expect(preview.blockers.contains { $0.contains("Group — other") })
    #expect(preview.staged == nil)
    return
  }
  let staged = try #require(preview.staged)
  #expect(staged.requiresActivationReview && staged.approvedImportedKeyboardRoutes(layout: target).isEmpty)
  let approved = try await ConfigurationWriter
    .prepareActivationApproval(in: ConfigurationReader.parse(staged.encoded()))
  var reviewed = try #require(approved.document.file)
  #expect(try reviewed.workflow(at: address).trigger?.source == file.workflow(at: address).trigger?.source)
  #expect(reviewed.approvedImportedKeyboardRoutes(layout: target)["first"]?.keys.first?.code == 30)
  #expect(reviewed.approvedImportedKeyboardRoutes(layout: source)["first"] == nil)
  try reviewed.editWorkflow(at: address) { $0.trigger = nil }
  #expect(reviewed.approvedImportedKeyboardRoutes(layout: target)["first"] == nil)
}

@Test(arguments: [false, true])
func `converted playback keeps the disabled sibling and original command`(archived: Bool) async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let keyboard = #"""
  {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[
  {"id":"inner","key":"ö","modifiers":["r@"]}]}}},
  "meta":{"enabled":true,"id":"key","name":""}}}
  """#
  let json = """
  [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["org.example.App"]},
    "workflows":[{"id":"w","name":"Indent","execution":"concurrent","commands":[
      {"menuBarCommand":{"meta":{"enabled":false,"id":"menu","name":""},"tokens":[{"menuItem":{"name":"Format"}},\
  {"menuItem":{"name":"Indent"}}]}},
      \(keyboard)
    ],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"8","modifiers":["~","@"]}]}}}]}]}]
  """
  try Data(json.utf8).write(to: url)
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
  var file = try #require(draft.document.file)
  let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
  if archived {
    try file.editWorkflow(at: address) { workflow in
      let key = workflow.commands[1]
      workflow.commands[1] = .init(
        id: key.id, name: key.name, isEnabled: key.isEnabled, kind: "keyboardCommand",
        content: key.content, legacyPayload: .init(keyboard),
      )
    }
  }
  let sourceID = "com.apple.keylayout.Swedish"
  let source = try await KeyCodeSystem.Layout(inputSourceID: sourceID).legacyShortcutLookup()
  let target = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let preview = try file.previewLayoutConversion(at: address, sourceID: sourceID, source: source, target: target)
  let staged = try #require(preview.staged)
  let approved = try await ConfigurationWriter
    .prepareActivationApproval(in: ConfigurationReader.parse(staged.encoded()))
  var reviewed = try #require(approved.document.file)
  let rows = try reviewed.workflow(at: address).commands
  #expect(try rows.map(\.legacyPayload?.source) == file.workflow(at: address).commands.map(\.legacyPayload?.source))
  #expect(!rows[0].isEffectivelyEnabled)
  #expect(rows[1].legacyPayload?.source == (archived ? keyboard : nil))
  guard case let .keyboardSequence(saved) = rows[1].content else { Issue.record("Missing original"); return }

  #expect(saved.layoutPlayback?.keys == [.init(label: "ö", modifiers: [.rightCommand], shortcutID: "inner")])
  let projected = try reviewed.applyingLayoutConversions(target).workflow(at: address).commands[1]
  guard case let .keyboardSequence(sequence) = projected.content else { Issue.record("Missing playback"); return }

  #expect(sequence.layoutPlayback?.keys == [.init(label: ";", modifiers: [.rightCommand], shortcutID: "inner")])
  let route = try #require(reviewed.approvedImportedKeyboardRoutes(layout: target)["w"])
  #expect(route.usesPlaybackEdges)
  #expect(route.generatedKeyboardSequence?.layoutPlayback?.keys == [.init(label: ";", modifiers: [.rightCommand])])
  try reviewed.editWorkflow(at: address) { $0.commands.removeFirst() }
  #expect(reviewed.approvedImportedKeyboardRoutes(layout: target)["w"] == nil)
}

@Test func `native output conversion cannot bypass the reviewed playback scope requirement`() async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let json = """
  [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["org.example.App"]},
    "workflows":[{"id":"w","name":"Indent","execution":"concurrent","commands":[
      {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"ö",\
  "modifiers":["r@"]}]}}},"meta":{"enabled":true,"id":"key","name":"Send Keystrokes"}}}
    ],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"8","modifiers":["~","@"]}]}}}]}]}]
  """
  try Data(json.utf8).write(to: url)
  let file = try #require((await ConfigurationWriter.prepareLegacyImport(from: url)).document.file)
  let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
  let row = try #require(file.workflow(at: address).commands.first)
  #expect(row.legacyPayload == nil && row.editableKeyboardSequence != nil)
  let sourceID = "com.apple.keylayout.Swedish"
  let source = try await KeyCodeSystem.Layout(inputSourceID: sourceID).legacyShortcutLookup()
  let target = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let preview = try file.previewLayoutConversion(at: address, sourceID: sourceID, source: source, target: target)
  #expect(preview.staged == nil && preview.scopedAlternative == nil)
  #expect(preview.blockers.contains("Only a scoped native menu or reviewed key playback can be converted."))
}

@Test func `typed bindings convert one shortcut and reject unsupported bindings`() async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let json = """
  [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["org.example.App"]},
    "workflows":[{"id":"w","name":"Menu","execution":"concurrent","commands":[{"menuBarCommand":{
      "meta":{"enabled":true,"id":"menu","name":""},"tokens":[{"menuItem":{"name":"View"}},{"menuItem":{"name":"Show"}}]
    }}],"trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[\
    {"key":"¨","id":"preserved","modifiers":["r@"]}]}}}]}]}]
  """
  try Data(json.utf8).write(to: url)
  var file = try #require((await ConfigurationWriter.prepareLegacyImport(from: url)).document.file)
  let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
  let sourceID = "com.apple.keylayout.Swedish"
  let source = try await KeyCodeSystem.Layout(inputSourceID: sourceID).legacyShortcutLookup()
  let target = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  file = try file.withholdingIncompleteWorkflows(layout: target)
  let preview = try file.previewLayoutConversion(at: address, sourceID: sourceID, source: source, target: target)
  let staged = try #require(preview.staged)
  let approved = try await ConfigurationWriter
    .prepareActivationApproval(in: ConfigurationReader.parse(staged.encoded()))
  let converted = try #require(approved.document.file?.workflow(at: address).keyboardBinding)
  #expect(converted.shortcuts == [.init(key: "¨", id: "preserved", modifiers: [.rightCommand])])
  #expect(approved.document.file?.approvedImportedKeyboardRoutes(layout: target)["w"]?.keys.first?.code == 30)
  #expect(try staged.workflow(at: address).trigger == nil)
  var stale = staged
  stale.requiresActivationReview = false
  stale.configurations[0].groups[0].workflows[0].keyboardBinding?.shortcuts[0].id = "changed"
  #expect(stale.approvedImportedKeyboardRoutes(layout: target)["w"] == nil)

  try checkLayoutReservations(file, address: address, sourceID: sourceID, source: source, target: target)

  file.configurations[0].groups[0].workflows[0].keyboardBinding = .init(
    shortcuts: [.init(key: "¨", modifiers: [.rightCommand]), .init(key: "a")],
  )
  #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
    try file.previewLayoutConversion(at: address, sourceID: sourceID, source: source, target: target)
  }
  file.configurations[0].groups[0].workflows[0].keyboardBinding = .init(
    shortcuts: [.init(key: "¨", modifiers: [.rightCommand])], allowRepeat: true, leaderKey: true,
  )
  let flags = try file.previewLayoutConversion(at: address, sourceID: sourceID, source: source, target: target)
  #expect(flags.staged == nil)
}

private func checkLayoutReservations(
  _ file: ConfigurationFile, address: ConfigurationWriter.WorkflowAddress, sourceID: String,
  source: KeyCodeSystem.Layout.ShortcutLookup, target: KeyCodeSystem.Layout.ShortcutLookup,
) throws {
  for archived in [false, true] {
    var reserved = file
    reserved.configurations[0].groups[0].shortcutReservations = [.init(
      id: "held", position: 0, isEnabled: true,
      trigger: archived ? .init(#"{"keyboardShortcuts":{"shortcuts":[{"key":"]","modifiers":["r@"]}]}}"#) : nil,
      keyboardBinding: archived ? nil : .init(shortcuts: [.init(key: "]", modifiers: [.rightCommand])]),
      generatedModifiers: nil,
    )]
    let conflict = try reserved.previewLayoutConversion(at: address, sourceID: sourceID, source: source, target: target)
    #expect(conflict.staged == nil && conflict.scopedAlternative == nil)
    #expect(conflict.blockers.contains("Conflict: Group — Reserved shortcut"))
  }

  var generated = file
  generated.configurations[0].groups[0].shortcutReservations = [.init(
    id: "generated", position: 0, isEnabled: true, trigger: nil,
    keyboardBinding: .init(shortcuts: [.init(key: "]", id: "root")]), generatedModifiers: [.rightCommand],
  )]
  let collision = try generated.previewLayoutConversion(at: address, sourceID: sourceID, source: source, target: target)
  #expect(collision.staged == nil && collision.scopedAlternative == nil)
}
