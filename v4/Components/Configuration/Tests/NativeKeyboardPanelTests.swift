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

@Test func `disabled Command Line argument stays opaque and never becomes a shell or panel`() async throws {
  let argument = #"{"commandLine":{"action":{"argument":{"contents":"  inert\n$VALUE  "}}}}"#
  let source = #"""
  [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[{
    "id":"target","name":"Disabled","disabled":true,"commands":[
      {"builtInCommand":{"kind":\#(argument),"meta":{"id":"line","name":"Line","enabled":true}}}
    ]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let bytes = try await ConfigurationWriter.prepareNativeUpgrade(imported.document.source, layout: layout)
  let file = try #require(try ConfigurationReader.parse(bytes).file)
  let workflow = try file.workflow(at: address)
  let row = try #require(workflow.commands.first)
  #expect(!workflow.isEnabled && workflow.importedKeyboardRoute == nil)
  #expect(!file.executionSupport(for: workflow).isRunnable && row.editableKeyboardPanel == nil)
  #expect(row.legacyPayload?.source.contains(argument) == true)
}
