import Commands
@testable import Configuration
import Foundation
import Testing

@Test func `JXA survives saving with exact source and distinct identities for revisions and copies`() async throws {
  let address = EditorFixture.target
  let original = try EditorFixture.snapshot(commands: [])
  let source = "  'e\u{301} $SELECTED_TEXT'\n"
  let addition = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setInlineJXA(at: address, commandID: nil, source: source)
  }
  var file = try #require(ConfigurationReader.parse(addition.document.source).file)
  let workflow = try file.workflow(at: address)
  let row = try #require(workflow.commands.first)
  let revision = try #require(row.inlineShellRevision)
  let saved = try #require(row.editableInlineJXA)
  #expect(saved.utf8.elementsEqual(source.utf8))
  #expect(file.requiresActivationReview)
  #expect(file.activationReview().workflowsRequiringInlineShellApproval.map(\.id) == [workflow.id])
  #expect(!workflow.executionSupport.supportsKeyboardActivation)
  #expect(!workflow.hasOnlyRepeatableCommands)
  #expect(row.editableLiteralInlineShell == nil)
  #expect(row.editableInlineAppleScript == nil)
  try file.setInlineJXA(at: address, commandID: row.id, source: source)
  #expect(try file.workflow(at: address).commands.first?.inlineShellRevision == revision)
  try file.setInlineJXA(at: address, commandID: row.id, source: "  'é $SELECTED_TEXT'\n")
  try file.duplicateCommand(row.id, at: address)
  let rows = try file.workflow(at: address).commands
  #expect(rows.first?.id == row.id)
  #expect(Set(rows.map(\.id)).count == 2)
  #expect(Set(rows.compactMap(\.inlineShellRevision) + [revision]).count == 3)
}

@Test(arguments: ["", " \n", "ok\0ignored"])
func `JXA rejects invalid source without changing the workflow`(source: String) throws {
  var file = try #require(EditorFixture.snapshot(commands: []).file)
  #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try file.setInlineJXA(at: EditorFixture.target, commandID: nil, source: source)
  }
  #expect(try file.workflow(at: EditorFixture.target).commands.isEmpty)
  #expect(!file.requiresActivationReview)
}
