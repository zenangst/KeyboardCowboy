@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let address = EditorFixture.target

@Test(arguments: ConfigurationDocument.CommandRow.KeyboardPanelAction.allCases)
func `panel creation is standalone and never enables manual execution or replay`(
  _ action: ConfigurationDocument.CommandRow.KeyboardPanelAction,
) async throws {
  let snapshot = try EditorFixture.snapshot(commands: [])
  let edit = try await ConfigurationWriter.prepareEdit(in: snapshot) {
    try $0.setKeyboardPanel(at: address, commandID: nil, action: action)
  }
  var file = try #require(try ConfigurationReader.parse(edit.document.source).file)
  let workflow = try file.workflow(at: address)
  let row = try #require(workflow.commands.first)
  #expect(row.editableKeyboardPanel == action && row.legacyPayload == nil)
  #expect(!file.executionSupport(for: workflow).isRunnable && !workflow.hasOnlyRepeatableCommands)
  #expect(workflow.importedKeyboardRoute == nil && file.keyboardActivations().isEmpty)
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try file.setKeyboardPanel(at: address, commandID: nil, action: action)
  }
  let other: ConfigurationDocument.CommandRow.KeyboardPanelAction = action == .windowSwitcher
    ? .recordMacro : .windowSwitcher
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try file.setKeyboardPanel(at: address, commandID: row.id, action: other)
  }
}

@Test func `only an approved macro owner receives a native digest and edits invalidate it`() async throws {
  let archived = ConfigurationDocument.CommandRow(
    id: "step", name: "Macro", isEnabled: true, kind: "builtInCommand", content: .unsupported,
    legacyPayload: .init(#"""
    {"builtInCommand":{"kind":{"macro":{"action":{"id":"slot","kind":{"record":{}}}}},
    "meta":{"id":"step","name":"Macro","enabled":true}}}
    """#),
  )
  let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  var file = try #require(try EditorFixture.snapshot(commands: [archived]).file)
  try file.editWorkflow(at: address) {
    $0.execution = "concurrent"
    $0.trigger = .init(#"{"keyboardShortcuts":{"shortcuts":[{"key":"j","modifiers":["r~","r@"]}]}}"#)
  }
  try file.importOriginalKeyboardTriggers(in: "group", layout: layout)
  file.requiresActivationReview = false
  let original = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["target"])
  var stale = file
  try stale.editWorkflow(at: address) {
    $0.importedKeyboardRoute?.navigationMacro = .init(remove: false, digest: Data())
  }
  stale.migrateNativeCommands(layout: layout)
  #expect(stale.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  #expect(try stale.workflow(at: address).commands[0].legacyPayload != nil)

  let bytes = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
  var native = try #require(try ConfigurationReader.parse(bytes).file)
  #expect(native.requiresActivationReview && native.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  native.requiresActivationReview = false
  let route = try #require(native.approvedImportedKeyboardRoutes(layout: layout)["target"])
  #expect(route.navigationMacro?.remove == false && route.navigationMacro != original.navigationMacro)
  #expect(route.keys == original.keys)
  try native.setKeyboardPanel(at: address, commandID: "step", action: .removeMacro)
  #expect(native.requiresActivationReview)
  native.requiresActivationReview = false
  #expect(native.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  let edited = try native.workflow(at: address).commands[0]
  guard case let .keyboardPanel(.removeMacro, id, meta) = edited.content else {
    Issue.record("Expected native Remove Macro")
    return
  }

  #expect(id == "slot" && meta.id == "step")
}

@Test func `duplicating a macro retains the action identity but not the command identity`() throws {
  var file = try #require(try EditorFixture.snapshot(commands: []).file)
  try file.setKeyboardPanel(at: address, commandID: nil, action: .recordMacro)
  let row = try #require(try file.workflow(at: address).commands.first)
  try file.duplicateCommand(row.id, at: address)
  let copy = try #require(try file.workflow(at: address).commands.last)
  try file.setKeyboardPanel(at: address, commandID: copy.id, action: .removeMacro)
  let mixed = try file.workflow(at: address)
  guard case let .keyboardPanel(.recordMacro, original, _) = mixed.commands[0].content,
        case let .keyboardPanel(.removeMacro, duplicate, _) = mixed.commands[1].content else {
    Issue.record("Expected independent panel controls")
    return
  }

  #expect(row.id != copy.id && original != nil && duplicate == original)
  #expect(mixed.navigationMacro == nil && !file.executionSupport(for: mixed).isRunnable)
}

@MainActor @Test(arguments: ["line", "enable", "disable"])
func `unresolved built-ins preserve their archive and withhold callers`(_ id: String) async throws {
  let line = id == "line"
  let enabled = id != "disable"
  let mode = #"{"id":"absent","name":"Same","isEnabled":false}"#
  let kind = line
    ? #"{"commandLine":{"action":{"argument":{"contents":"  inert\r\n$VALUE e\u0301  "}}}}"#
    : #"{"userMode":{"action":"\#(id)","mode":\#(mode)}}"#
  let archive = #"""
  {"builtInCommand":{"kind":\#(kind),"meta":{"id":"\#(id)","name":"Line","enabled":\#(enabled)}}}
  """#
  let source = #"""
  [{"id":"config","name":"Config","userModes":[{"id":"other","name":"Same","isEnabled":false}],
  "groups":[{"id":"group","name":"Group","workflows":[{
    "id":"target","name":"Target","disabled":\#(line),"commands":[\#(archive)],
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"k","modifiers":["r@"]}]}}}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let fresh = try ConfigurationWriter.NativePublication(importing: imported, layout: layout)
  var stored = try #require(imported.document.file)
  stored.configurations[0].groups[0].workflows[0].commands[0] = .init(
    id: id, name: "Line", isEnabled: enabled, kind: "builtInCommand", content: .unsupported,
    legacyPayload: .init(archive),
  )
  addModeCallers(&stored)
  let data = try stored.encoded()
  try data.write(to: url)
  let bytes = try await ConfigurationWriter.prepareNativeUpgrade(data, layout: layout)
  let upgraded = try #require(try ConfigurationReader.parse(bytes).file)
  for file in [try #require(imported.document.file), upgraded] {
    let workflow = try file.workflow(at: address)
    let row = try #require(workflow.commands.first)
    #expect(workflow.isEnabled == !line && workflow.importedKeyboardRoute == nil)
    #expect(row.id == id && row.isEnabled == enabled)
    #expect(row.legacyPayload?.source.utf8.elementsEqual(archive.utf8) == true)
    #expect(!file.executionSupport(for: workflow).isRunnable && row.editableKeyboardPanel == nil)
    #expect(row.editableUserMode == nil && row.nativeShell == nil)
    #expect(row.inlineShellRevision == nil && row.keyboardScriptDigest == nil)
    if line {
      try checkCommandLineDraft(file, row: row, workflow: workflow)
    } else {
      try checkMissingMode(file, row: row, action: id)
    }
  }
  try checkBuiltInReport(fresh, id: id, callers: [])
  try await checkBuiltInReport(.init(upgrading: url, layout: layout), id: id, callers: ["parent", "root"])
}

private func addModeCallers(_ stored: inout ConfigurationFile) {
  for (caller, target) in [("parent", "target"), ("root", "parent")] {
    stored.configurations[0].groups[0].workflows.append(.init(
      id: caller, name: caller, isEnabled: true, commands: [
        .init(id: "call-\(caller)", name: "", isEnabled: true, kind: "runWorkflow",
              content: .runWorkflow(.init(workflowID: target, meta: .init(id: "call-\(caller)")))),
      ],
    ))
  }
}

private func checkMissingMode(
  _ file: ConfigurationFile, row: ConfigurationDocument.CommandRow, action: String,
) throws {
  guard case let .unresolvedUserMode(saved, id, name, flag, meta) = row.content
  else { Issue.record("Expected a typed unresolved reference"); return }

  #expect(saved.rawValue == action && id == "absent" && name == "Same" && !flag)
  #expect(meta.id == row.id && meta.name == "Line" && meta.isEnabled == row.isEnabled)
  var copy = file
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try copy.setUserMode(at: address, commandID: row.id, action: saved, modeID: "other")
  }
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try copy.setCommandEnabled(!meta.isEnabled, commandID: row.id, at: address)
  }
  copy.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = nil
  let workflow = try copy.workflow(at: address)
  #expect(!workflow.hasOnlyRepeatableCommands && !copy.executionSupport(for: workflow).isRunnable)
  #expect(copy.incompleteMigrationWorkflowIDs.contains(workflow.id))
}

private func checkBuiltInReport(
  _ plan: ConfigurationWriter.NativePublication, id: String, callers: [String],
) throws {
  let entries = plan.report.workflows
  #expect(entries.map(\.workflowID) == ["target"] + callers)
  #expect(entries.allSatisfy { $0.withheld && $0.commandIDs == $0.blockingCommandIDs && $0.retiredCommandIDs.isEmpty })
  #expect(entries.map(\.commandIDs) == [[id]] + callers.map { ["call-\($0)"] })
  #expect(entries.allSatisfy { !$0.commandIDs.isEmpty })
  let file = try #require(plan.document.file)
  #expect(file.requiresActivationReview && file.activationReview().workflowsRequiringInlineShellApproval.isEmpty)
  let group = try #require(file.configurations.first?.groups.first)
  #expect(group.workflows.isEmpty)
  let claim = try #require(group.shortcutReservations?.first)
  #expect(claim.id == "target" && claim.position == 0 && claim.isEnabled == (id != "line"))
  #expect(claim.keyboardBinding?.shortcuts == [.init(key: "k", modifiers: [.rightCommand])])
}

private func checkCommandLineDraft(
  _ file: ConfigurationFile, row: ConfigurationDocument.CommandRow, workflow: ConfigurationDocument.Workflow,
) throws {
  guard case let .unresolvedCommandLine(argument, metadata) = row.content
  else { Issue.record("Expected a typed, non-executable Command Line draft"); return }

  #expect(argument == "  inert\r\n$VALUE e\u{301}  ")
  #expect(metadata.id == row.id && metadata.name == "Line" && metadata.isEnabled)
  #expect(!workflow.hasOnlyRepeatableCommands && file.incompleteMigrationWorkflowIDs.contains(workflow.id))
  var copy = file
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try copy.setCommandEnabled(false, commandID: row.id, at: address)
  }
}
