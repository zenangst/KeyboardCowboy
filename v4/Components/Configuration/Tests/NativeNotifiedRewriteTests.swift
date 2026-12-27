import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let address = EditorFixture.target
private let archive = #"""
{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[
{"id":"original-key","key":".","modifiers":["^","~","@"]}]}}},
"meta":{"id":"step","name":"Notification","enabled":true,"notification":"commandPanel"}}}
"""#

@MainActor @Test func `native upgrade preserves an approved opaque rewrite without granting execution`() async throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let file = try notifiedRewrite(layout: layout)
  let original = try #require(file.approvedImportedKeyboardRoutes(layout: layout)[address.workflowID])
  let pending = try await publish(file, layout: layout)
  let candidate = try #require(pending.file)
  #expect(candidate.requiresActivationReview && candidate.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  #expect(candidate.keyboardActivations().isEmpty)
  let workflow = try candidate.workflow(at: address)
  let row = try #require(workflow.commands.first)
  #expect(row.legacyPayload == nil && row.kind == "keyboardSequence")
  let sequence = try #require(row.editableKeyboardSequence)
  #expect(sequence.meta == original.replacementNotification && sequence.meta.notification == .commandPanel)
  #expect(sequence.layoutPlayback?.keys.first?.shortcutID == "original-key")
  #expect(!candidate.executionSupport(for: workflow).isRunnable && !workflow.hasOnlyRepeatableCommands)
  #expect(candidate.activationReview().keyboardOnlyWorkflows.map(\.id) == [address.workflowID])

  let approval = try await ConfigurationWriter.prepareActivationApproval(in: pending)
  var approved = try #require(approval.document.file)
  #expect(approved.approvedImportedKeyboardRoutes(layout: layout) == [address.workflowID: original])
  #expect(approved.legacyKeyboardRoutes(layout: layout, requireMarker: false) ==
    file.legacyKeyboardRoutes(layout: layout, requireMarker: false))
  let playback = try #require(sequence.layoutPlayback)
  var keys = playback.keys
  keys[0].label = "x"
  for replacement in [.init(keys: keys, iterations: 1), playback] {
    let wasReviewed = try approved.workflow(at: address).importedKeyboardRoute != nil
    try approved.setLayoutPlayback(at: address, commandID: row.id, playback: replacement)
    #expect(approved.requiresActivationReview == wasReviewed)
    approved = try #require(try ConfigurationReader.parse(approved.encoded()).file)
    let edited = try approved.workflow(at: address)
    #expect(edited.importedKeyboardRoute == nil)
    #expect(!approved.executionSupport(for: edited).isRunnable && !edited.hasOnlyRepeatableCommands)
    approved.requiresActivationReview = false
    #expect(approved.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  }
}

@MainActor @Test(arguments: ["unmarked", "stale", "disabled", "conflict", "pending"])
func `native upgrade leaves other opaque rewrites withheld`(_ state: String) async throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  var file = try notifiedRewrite(layout: layout)
  var group = file.configurations[0].groups[0]
  switch state {
  case "unmarked": group.workflows[0].importedKeyboardRoute = nil
  case "stale": group.workflows[0].importedKeyboardRoute?.dispatchesRepeat = false
  case "disabled": group.workflows[0].isEnabled = false
  case "conflict":
    group.workflows.insert(.init(
      id: "blocker", name: "Prior claim", isEnabled: true, commands: [], trigger: group.workflows[0].trigger,
    ), at: 0)
  default: file.requiresActivationReview = true
  }
  file.configurations[0].groups[0] = group
  #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  let pending = try await publish(file, layout: layout)
  let candidate = try #require(pending.file)
  #expect(candidate.requiresActivationReview)
  #expect(throws: ConfigurationWriter.SaveError.workflowNotFound) { try candidate.workflow(at: address) }
  #expect(candidate.configurations[0].groups[0].keyboardClaimRows.contains { $0.id == address.workflowID })
}

private func notifiedRewrite(layout: KeyCodeSystem.Layout.ShortcutLookup) throws -> ConfigurationFile {
  let row = ConfigurationDocument.CommandRow(
    id: "step", name: "Notification", isEnabled: true, kind: "keyboardCommand", content: .unsupported,
    legacyPayload: .init(archive),
  )
  var file = try #require(try EditorFixture.snapshot(commands: [row]).file)
  try file.editWorkflow(at: address) {
    $0.trigger = .init(#"{"keyboardShortcuts":{"shortcuts":[{"key":"F3","modifiers":["@"]}]}}"#)
  }
  try file.importOriginalKeyboardTriggers(in: address.groupID, layout: layout)
  file.requiresActivationReview = false
  return file
}

private func publish(
  _ file: ConfigurationFile, layout: KeyCodeSystem.Layout.ShortcutLookup,
) async throws -> ConfigurationDocument {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try file.encoded().write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  return try await ConfigurationWriter.NativePublication(upgrading: url, layout: layout).document
}
