import Commands
@testable import Configuration
import Foundation
import Testing

extension InlineShellApprovalTests {
  @Test func `identical source identity and nonce never transfer consent between shell and JXA`() async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first"])
    let shell = try #require(fixture.review(document))
    try InlineShellApproval.approve(shell, at: fixture.location)
    let edit = try await ConfigurationWriter.prepareEdit(in: document) { file in
      try file.editWorkflow(at: Fixture.address) { workflow in
        let row = workflow.commands[0]
        guard case var .script(script) = row.content else { throw ConfigurationWriter.SaveError.commandNotFound }

        script.kind = .appleScript(variant: .jxa)
        workflow.commands[0] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .script(script), inlineShellRevision: row.inlineShellRevision,
        )
      }
    }
    try ConfigurationWriter.save(edit, at: fixture.location)
    let jxa = try #require(fixture.review(edit.document))
    #expect(jxa.isInlineJXA && jxa.source.utf8.elementsEqual(shell.source.utf8))
    #expect(InlineShellApproval.approvedSource(for: jxa, at: fixture.location) == nil)
    try InlineShellApproval.approve(jxa, at: fixture.location)
    try document.source.write(to: fixture.location.url, options: .atomic)
    #expect(InlineShellApproval.approvedSource(for: shell, at: fixture.location) == nil)
  }

  @Test func `inline JXA requires separate manual consent and exact source`() async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first"])
    let shell = try #require(fixture.review(document))
    try InlineShellApproval.approve(shell, at: fixture.location)

    let edit = try await ConfigurationWriter.prepareEdit(in: document) {
      try $0.setInlineJXA(at: Fixture.address, commandID: nil, source: Fixture.source)
    }
    try ConfigurationWriter.save(edit, at: fixture.location)
    let jxaRow = try #require(edit.document.file?.workflow(at: Fixture.address).commands.first(where: {
      $0.editableInlineJXA != nil
    }))
    let jxa = try #require(fixture.review(edit.document, jxaRow.id))
    #expect(jxa.isInlineJXA)
    #expect(jxa.source.utf8.elementsEqual(Fixture.source.utf8))
    #expect(InlineShellApproval.approvedSource(for: jxa, at: fixture.location) == nil)
    try InlineShellApproval.approve(jxa, at: fixture.location)
    #expect(InlineShellApproval.isApproved(jxa, at: fixture.location))
    #expect(InlineShellApproval.approvedSource(for: jxa, at: fixture.location) == jxa.source)

    let store = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.sidecar)) as? [String: Any])
    let entries = try #require(store["entries"] as? [[String: Any]])
    #expect(entries.count == 2)
    #expect(Set(entries.compactMap { $0["policy"] as? String }).count == 2)

    let changed = try await ConfigurationWriter.prepareEdit(in: edit.document) {
      try $0.setInlineJXA(at: Fixture.address, commandID: jxaRow.id, source: Fixture.source + "\n")
    }
    try ConfigurationWriter.save(changed, at: fixture.location)
    let revised = try #require(fixture.review(changed.document, jxaRow.id))
    #expect(revised.isInlineJXA)
    #expect(!InlineShellApproval.isApproved(revised, at: fixture.location))
  }
}
