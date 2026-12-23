import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

extension InlineShellApprovalTests {
  @MainActor
  @Test(arguments: ["shell", "direct", "executable", "fileInterpreter", "selectionTemplate", "lastKeyTemplate"])
  func `AppleScript with conflicting shell semantics cannot run or claim a shortcut`(_ mode: String) async throws {
    let fixture = try Fixture()
    let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"q","modifiers":["fn"]}]}}"#
    var script = Command.Script(
      kind: .appleScript(variant: .regular), source: .inline("  -- e\u{301}\r\n"),
      meta: .init(id: "first", name: "Script"),
    )
    script.shellExecution = try #require(Command.Script.ShellExecution(rawValue: mode))
    let data = try JSONEncoder().encode(["scriptCommand": script])
    let payload = try #require(String(data: data, encoding: .utf8))
    let (_, preview) = try await fixture.previewLegacy(payload, trigger: trigger)
    var file = try #require(preview.document.file)
    let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let imported = try file.workflow(at: Fixture.address)
    #expect(imported.commands[0].legacyPayload?.source.utf8.elementsEqual(payload.utf8) == true)
    #expect(!imported.executionSupport.isRunnable)
    let pending = try file.withholdingIncompleteWorkflows(layout: layout)
    let group = pending.configurations[0].groups[0]
    #expect(group.workflows.isEmpty && group.shortcutReservations?.map(\.id) == [imported.id])
    #expect(group.shortcutReservations?.first?.keyboardBinding?.shortcuts == [.init(key: "q", modifiers: [.function])])
    file.requiresActivationReview = false
    for archive in [LegacyJSON(payload), nil] {
      try file.editWorkflow(at: Fixture.address) {
        $0.commands[0] = .init(
          id: "first", name: "Script", isEnabled: true, kind: "scriptCommand",
          content: .script(script), legacyPayload: archive,
        )
      }
      let workflow = try file.workflow(at: Fixture.address)
      #expect(!workflow.executionSupport.isRunnable)
      #expect(!workflow.hasOnlyRepeatableCommands)
      #expect(workflow.commands[0].editableInlineAppleScript == nil)
      #expect(file.incompleteMigrationWorkflowIDs.contains(workflow.id))
      #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)[workflow.id] == nil)
    }
  }

  @MainActor
  @Test func `inline AppleScript upgrade preserves proposals but not prior keyboard consent`() async throws {
    let fixture = try Fixture()
    let script = Command.Script(
      kind: .appleScript(variant: .regular), source: .inline("  -- e\u{301}\r\n"),
      meta: .init(id: "first", name: "Script"),
    )
    let data = try JSONEncoder().encode(["scriptCommand": script])
    let payload = try #require(String(data: data, encoding: .utf8))
    let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"q","modifiers":["fn"]}]}}"#
    let (_, preview) = try await fixture.previewLegacy(payload, trigger: trigger)
    var file = try #require(preview.document.file)
    try file.editWorkflow(at: Fixture.address) {
      $0.commands[0] = .init(
        id: "first", name: "Script", isEnabled: true, kind: "scriptCommand",
        content: .script(script), legacyPayload: .init(payload),
      )
    }
    file.requiresActivationReview = false
    let bytes = try file.encoded()
    try bytes.write(to: fixture.location.url)
    func review(_ document: ConfigurationDocument) -> InlineShellApproval.Review? {
      InlineShellApproval.keyboardReview(
        in: document, at: fixture.location, workflow: Fixture.address, commandID: "first",
      )
    }
    let old = try #require(review(ConfigurationReader.parse(bytes)))
    try InlineShellApproval.approve(old, at: fixture.location)
    let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(bytes, layout: layout)
    let pending = try ConfigurationReader.parse(upgraded)
    #expect(review(pending) == nil)
    let document = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    try document.source.write(to: fixture.location.url)
    let proposal = try #require(review(document))
    #expect(proposal.binding == old.binding && proposal.source.utf8.elementsEqual(old.source.utf8))
    #expect(InlineShellApproval.approvedKeyboardReviews(in: document, at: fixture.location).isEmpty)
    #expect(fixture.review(document) == nil)
    let row = try #require(document.file?.workflow(at: Fixture.address).commands.first)
    #expect(row.legacyPayload == nil && row.originalInlineAppleScript == script)
    let changed = try await ConfigurationWriter.prepareEdit(in: document) {
      try $0.setInlineAppleScript(at: Fixture.address, commandID: "first", source: "  -- é\r\n")
    }
    let edited = try await ConfigurationWriter.prepareActivationApproval(in: changed.document).document
    #expect(review(edited) == nil)
  }
}
