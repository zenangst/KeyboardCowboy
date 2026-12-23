import Commands
@testable import Configuration
import Foundation
import Testing

struct ConfigurationNewShellTests {
  private static let address = EditorFixture.target

  @Test func `executable paths stay one literal argument and never become shell text`() throws {
    var file = try #require(try EditorFixture.snapshot(commands: []).file)
    #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try file.appendShell("relative", executable: true, at: Self.address)
    }
    let path = "/fixture/file with spaces; echo"
    try file.appendShell(path, executable: true, at: Self.address)
    let row = try file.workflow(at: Self.address).commands[0]
    #expect(row.nativeShell?.source == .path(path) && row.nativeShell?.shellExecution == .executable)
    #expect(row.keyboardScriptDigest == nil && file.requiresActivationReview)
    let review = InlineShellApproval.reviewedSource(row, single: true, keyboard: false)
    #expect(review?.executableShellArguments == [path])
    try file.setLiteralInlineShellSource("/fixture/new", commandID: row.id, at: Self.address)
    let edited = try file.workflow(at: Self.address).commands[0]
    #expect(edited.nativeShell?.source == .path("/fixture/new"))
    #expect(edited.inlineShellRevision != row.inlineShellRevision)
  }

  @Test func `Inline shell persists as a fresh unapproved command`() async throws {
    let original = try EditorFixture.snapshot(commands: [])
    let edit = try await ConfigurationWriter.prepareEdit(in: original) {
      try $0.appendInlineShell("echo hello", at: Self.address)
    }
    let file = try #require(edit.document.file)
    let row = try #require(file.workflow(at: Self.address).commands.last)
    let script = try #require(row.editableLiteralInlineShell)

    #expect(row.id == script.command.meta.id && UUID(uuidString: row.id) != nil)
    #expect(row.name == "Inline Shell Script" && row.isEnabled == true)
    #expect(row.legacyPayload == nil)
    #expect(row.inlineShellRevision != nil)
    #expect(script.source == "echo hello")
    #expect(file.requiresActivationReview)

    let data = try file.encoded()
    let persisted = try #require(ConfigurationReader.parse(data).file)
    let savedRow = try #require(persisted.workflow(at: Self.address).commands.last)
    #expect(savedRow.editableLiteralInlineShell?.source == "echo hello")
    #expect(savedRow.inlineShellRevision == row.inlineShellRevision)
    #expect(persisted.requiresActivationReview)
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    let review = try #require(InlineShellApproval.review(
      in: edit.document, at: location, workflow: Self.address, commandID: row.id,
    ))
    #expect(InlineShellApproval.approvedSource(for: review, at: location) == nil)
    let changed = try await ConfigurationWriter.prepareEdit(in: edit.document) {
      try $0.setLiteralInlineShellSource("echo changed", commandID: row.id, at: Self.address)
    }
    let updated = try #require(changed.document.file?.workflow(at: Self.address).commands.last)
    #expect(updated.inlineShellRevision != row.inlineShellRevision)
    #expect(updated.id == row.id)
  }

  @Test func `Inline shell rejects invalid source`() async throws {
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try await ConfigurationWriter.prepareEdit(in: EditorFixture.snapshot(commands: [])) {
        try $0.appendInlineShell(" \n", at: Self.address)
      }
    }
  }
}
