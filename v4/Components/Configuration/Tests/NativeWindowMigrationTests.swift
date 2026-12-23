import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let address = EditorFixture.target

@Test(arguments: [Command.WindowFocus.Kind.moveFocusToNextWindowFront, .moveFocusToNextWindowGlobal,
                  .moveFocusToPreviousWindowGlobal])
func `native focus bindings keep their selection and replay policy`(_ kind: Command.WindowFocus.Kind) throws {
  let row = ConfigurationDocument.CommandRow.windowFocus(kind, name: "Front")
  var workflow = try #require(try EditorFixture.snapshot(commands: [row]).file?.workflow(at: address))
  workflow.importedKeyboardRoute = .init(keys: [], bundleIdentifier: nil)
  #expect(workflow.importedOriginalWindowFocus == nil)
  #expect(!workflow.hasOnlyRepeatableCommands)
  #expect(workflow.hasNativeImportedKeyboardAction)
  workflow.importedKeyboardRoute?.windowFocusKind = kind
  #expect(workflow.importedOriginalWindowFocus?.kind == kind)
  #expect(!workflow.hasNativeImportedKeyboardAction)
  #expect(workflow.hasOnlyRepeatableCommands)
}

@Test func `only a valid archived global cycle receives a saved selector during upgrade`() async throws {
  let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  var row = ConfigurationDocument.CommandRow.windowFocus(.moveFocusToNextWindowGlobal, name: "Cycle")
  let focus = try #require(row.editableWindowFocus)
  let bytes = try JSONEncoder().encode(["windowFocusCommand": focus])
  row.legacyPayload = .init(try #require(String(data: bytes, encoding: .utf8)))
  var file = try #require(try EditorFixture.snapshot(commands: [row]).file)
  file.configurations[0].groups[0].rule = .init(#"{"allowedBundleIdentifiers":["com.example.Source"]}"#)
  file.configurations[0].groups[0].workflows[0].trigger = .init(
    #"{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["@"]}]}}"#,
  )
  try file.importOriginalKeyboardTriggers(in: "group", layout: layout)
  file.requiresActivationReview = false
  var expected = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["target"])
  #expect(expected.windowFocusKind == nil)
  try checkCycleEdits(file, layout: layout)
  var mismatched = file
  var changed = focus
  changed.kind = .moveFocusToPreviousWindowGlobal
  mismatched.configurations[0].groups[0].workflows[0].commands[0] = .init(
    id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
    content: .windowFocus(changed), legacyPayload: row.legacyPayload,
  )
  #expect(mismatched.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  mismatched.migrateNativeCommands(layout: layout)
  #expect(try mismatched.workflow(at: address).commands[0].legacyPayload?.source == row.legacyPayload?.source)
  var stale = file
  stale.configurations[0].groups[0].workflows[0].importedKeyboardRoute = .init(keys: [], bundleIdentifier: nil)
  stale.migrateNativeCommands(layout: layout)
  #expect(stale.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  #expect(try stale.workflow(at: address).commands[0].legacyPayload != nil)

  file.migrateNativeCommands(layout: layout)
  #expect(file.requiresActivationReview && file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  let upgraded = try file.workflow(at: address)
  #expect(upgraded.commands[0].legacyPayload == nil && upgraded.importedOriginalWindowFocus == focus)
  file.requiresActivationReview = false
  expected.windowFocusKind = focus.kind
  #expect(file.approvedImportedKeyboardRoutes(layout: layout) == ["target": expected])
  try checkCycleEdits(file, layout: layout)
}

private func checkCycleEdits(_ original: ConfigurationFile, layout: KeyCodeSystem.Layout.ShortcutLookup) throws {
  var file = original
  let workflow = try file.workflow(at: address)
  let id = workflow.commands[0].id
  try file.setWindowFocus(at: address, commandID: id, kind: .moveFocusToNextWindowGlobal)
  #expect(!file.requiresActivationReview)
  #expect(file.approvedImportedKeyboardRoutes(layout: layout)["target"] == workflow.importedKeyboardRoute)
  try file.setWindowFocus(at: address, commandID: id, kind: .moveFocusToPreviousWindowGlobal)
  #expect(file.requiresActivationReview)
  file = try #require(ConfigurationReader.parse(file.encoded()).file)
  let edited = try file.workflow(at: address)
  #expect(edited.importedKeyboardRoute == nil && !edited.hasOnlyRepeatableCommands)
  #expect(edited.commands[0].legacyPayload?.source == workflow.commands[0].legacyPayload?.source)
  #expect(edited.trigger?.source == workflow.trigger?.source && edited.keyboardBinding == workflow.keyboardBinding)
  try file.setWindowFocus(at: address, commandID: id, kind: .moveFocusToNextWindowGlobal)
  file.requiresActivationReview = false
  #expect(file.approvedImportedKeyboardRoutes(layout: layout)["target"] == nil)
}

@Test func `fresh window commands import as native editable rows`() async throws {
  let source = Data(
    """
    [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[{"id":"target",\
    "name":"Workflow","commands":[{"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal",\
    "meta":{"id":"focus","name":"Focus","enabled":true}}},{"windowTilingCommand":{"kind":"fill",\
    "meta":{"id":"tiling","name":"Tiling","enabled":true}}},{"windowManagementCommand":{\
    "animationDuration":0,"kind":{"center":{}},"meta":{"id":"management","name":"Management","enabled":true}}}]}]}]}]
    """.utf8,
  )
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try source.write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let rows = try #require(preview.document.file?.workflow(at: address).commands)
  #expect(rows.count == 3 && rows.allSatisfy { $0.legacyPayload == nil })
  #expect(rows[0].editableWindowFocus?.kind == .moveFocusToNextWindowGlobal)
  #expect(rows[1].editableWindowTiling?.kind == .fill)
  #expect(rows[2].editableWindowManagement?.kind == .center)

  let edited = try await ConfigurationWriter.prepareEdit(in: preview.document) {
    try $0.setWindowFocus(at: address, commandID: "focus", kind: .moveFocusToPreviousWindowGlobal)
    try $0.setWindowTiling(at: address, commandID: "tiling", kind: .right)
    try $0.setWindowManagement(at: address, commandID: "management", kind: .fullscreen(padding: 8))
  }
  let saved = try #require(edited.document.file?.workflow(at: address).commands)
  #expect(saved[0].editableWindowFocus?.kind == .moveFocusToPreviousWindowGlobal)
  #expect(saved[1].editableWindowTiling?.kind == .right)
  #expect(saved[2].editableWindowManagement?.kind == .fullscreen(padding: 8))
  #expect(saved.allSatisfy { $0.legacyPayload == nil })
  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  var archived = try #require(edited.document.file)
  try archived.editWorkflow(at: address) { workflow in
    workflow.commands[2].legacyPayload = .init(#"""
    {"windowManagementCommand":{"animationDuration":0,"kind":{"center":{}},
    "meta":{"id":"management","name":"Management","enabled":true}}}
    """#)
  }
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(archived.encoded(), layout: layout)
  let upgradedRows = try #require(ConfigurationReader.parse(upgraded).file?.workflow(at: address).commands)
  #expect(upgradedRows[0].editableWindowFocus?.kind == .moveFocusToPreviousWindowGlobal)
  #expect(upgradedRows[1].editableWindowTiling?.kind == .right)
  #expect(upgradedRows[2].editableWindowManagement?.kind == .fullscreen(padding: 8))
  #expect(upgradedRows.allSatisfy { $0.legacyPayload == nil })
}

@Test(arguments: ["missing", "zero", "nonzero", "malformed"])
func `window management duration controls native upgrade eligibility`(duration: String) async throws {
  let durationField = switch duration {
  case "missing": ""
  case "zero": #""animationDuration":0,"#
  case "nonzero": #""animationDuration":0.2,"#
  default: #""animationDuration":"0","#
  }
  let payload = """
  {"windowManagementCommand":{\(durationField)"kind":{"center":{}},\
  "meta":{"id":"management","name":"Management","enabled":true}}}
  """
  let data = Data(
    """
    [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[{"id":"target",\
    "name":"Workflow","commands":[\(payload)]}]}]}]
    """.utf8,
  )
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try data.write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let row = try #require(preview.document.file?.workflow(at: address).commands.first)

  if duration == "nonzero" || duration == "malformed" {
    #expect(row.editableWindowManagement == nil)
    #expect(row.legacyPayload?.source.contains("animationDuration") == true)
    #expect(try !preview.document.file!.workflow(at: address).executionSupport.isRunnable)
  } else {
    #expect(row.editableWindowManagement?.kind == .center)
    #expect(row.legacyPayload == nil)
  }

  let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(preview.document.source, layout: layout)
  let upgradedRow = try #require(ConfigurationReader.parse(upgraded).file?.workflow(at: address).commands.first)
  if duration == "nonzero" || duration == "malformed" {
    #expect(upgradedRow.editableWindowManagement == nil)
    #expect(upgradedRow.legacyPayload?.source.contains("animationDuration") == true)
  } else {
    #expect(upgradedRow.editableWindowManagement?.kind == .center)
    #expect(upgradedRow.legacyPayload == nil)
  }
}
