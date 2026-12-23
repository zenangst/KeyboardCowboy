import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

extension InlineShellApprovalTests {
  @MainActor @Test(arguments: ["dependency", "disabled", "missingRevision", "shellMode", "keyboardPin", "literal"])
  func `output dependent JXA cannot silently become a reviewed literal`(_ scenario: String) async throws {
    let fixture = try Fixture()
    var script = Command.Script(
      kind: .appleScript(variant: .jxa), source: .inline("'$result'\r\n"),
      meta: .init(id: "jxa", name: "Consumer", notification: .capsule),
    )
    let payload = try JSONEncoder().encode(["scriptCommand": script])
    let tail = Command.Script(
      kind: .appleScript(variant: .regular), source: .path("/tmp/unused.scpt"),
      meta: .init(id: "tail", name: "Tail", isEnabled: false),
    )
    let end = try JSONEncoder().encode(["scriptCommand": tail])
    let commands = try [Fixture.legacyPayload, #require(String(data: payload, encoding: .utf8)),
                        #require(String(data: end, encoding: .utf8))]
    let (_, draft) = try await fixture.previewLegacy(
      commands.joined(separator: ","), trigger: #"{"keyboardShortcuts":{"shortcuts":[{"key":"k","modifiers":["@"]}]}}"#,
    )
    var file = try #require(draft.document.file)
    try file.setWorkflowEnabled(false, at: Fixture.address)
    if scenario == "dependency" || scenario == "disabled" {
      let rows = try file.workflow(at: Fixture.address).commands
      checkDependency(rows, script: script)
      if scenario == "disabled" {
        try file.editWorkflow(at: Fixture.address) {
          $0.commands[1] = .init(id: "jxa", name: "Consumer", isEnabled: false, kind: "scriptCommand",
                                 content: rows[1].content)
        }
      }
    } else {
      if scenario == "shellMode" { script.shellExecution = .shell }
      try file.editWorkflow(at: Fixture.address) {
        $0.commands[1] = .init(
          id: "jxa", name: "Consumer", isEnabled: true, kind: "scriptCommand", content: .script(script),
          inlineShellRevision: scenario == "missingRevision" ? nil : UUID(),
          keyboardScriptDigest: scenario == "keyboardPin" ? Data([1]) : nil,
        )
      }
    }
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let workflow = try file.workflow(at: Fixture.address)
    let literal = scenario == "literal"
    #expect(workflow.executionSupport.isRunnable == literal)
    #expect((workflow.commands[1].editableInlineJXA != nil) == literal)
    let group = try file.withholdingIncompleteWorkflows(layout: layout).configurations[0].groups[0]
    #expect(group.workflows.isEmpty == !literal)
    if !literal {
      #expect(group.shortcutReservations?.map(\.id) == ["workflow"])
      #expect(fixture.review(try ConfigurationReader.parse(file.encoded()), "jxa") == nil)
    }
  }

  private func checkDependency(_ rows: [ConfigurationDocument.CommandRow], script: Command.Script) {
    guard case let .outputJXA(saved, producer, variable) = rows[1].content else {
      Issue.record("Missing native JXA dependency")
      return
    }

    #expect(rows[1].legacyPayload == nil && producer == rows[0].id && variable == "result")
    #expect(saved == script && rows[1].inlineShellRevision == nil)
  }

  @Test @MainActor func `literal JXA import and stored upgrade require new independent manual consent`() async throws {
    let fixture = try Fixture()
    let source = "  'e\u{301}'\r\n"
    let script = Command.Script(
      kind: .appleScript(variant: .jxa), source: .inline(source), meta: .init(id: "first", name: "JXA"),
    )
    let bytes = try JSONEncoder().encode(["scriptCommand": script])
    let payload = try #require(String(data: bytes, encoding: .utf8))
    let (_, preview) = try await fixture.previewLegacy(payload)
    let address = Fixture.address
    var file = try #require(preview.document.file)
    let fresh = try #require(file.workflow(at: address).commands.first)
    #expect(fresh.legacyPayload == nil)
    #expect(fresh.editableInlineJXA?.utf8.elementsEqual(source.utf8) == true)
    try preview.document.source.write(to: fixture.location.url)
    let review = try #require(fixture.review(preview.document))
    try InlineShellApproval.approve(review, at: fixture.location)
    try file.editWorkflow(at: address) {
      $0.commands[0] = .init(
        id: fresh.id, name: fresh.name, isEnabled: true, kind: fresh.kind,
        content: .unsupported, legacyPayload: .init(payload),
      )
    }
    file.requiresActivationReview = false
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
    #expect(try await ConfigurationWriter.prepareNativeUpgrade(upgraded, layout: layout) == upgraded)
    try upgraded.write(to: fixture.location.url)
    let pending = try ConfigurationReader.parse(upgraded)
    let row = try #require(pending.file?.workflow(at: address).commands.first)
    #expect(pending.file?.requiresActivationReview == true)
    #expect(row.editableInlineJXA?.utf8.elementsEqual(source.utf8) == true)
    #expect(row.inlineShellRevision != fresh.inlineShellRevision)
    let newReview = try #require(fixture.review(pending))
    #expect(!InlineShellApproval.isApproved(newReview, at: fixture.location))
    let edit = try await ConfigurationWriter.prepareEdit(in: pending) {
      try $0.setInlineJXA(at: address, commandID: "first", source: "42")
    }
    let saved = try ConfigurationReader.parse(edit.document.source)
    #expect(try saved.file?.workflow(at: address).commands.first?.editableInlineJXA == "42")
  }

  @Test(arguments: [true, false])
  func `JXA requiring runtime interpolation or composition stays archived`(_ composed: Bool) async throws {
    let fixture = try Fixture()
    let script = Command.Script(
      kind: .appleScript(variant: .jxa), source: .inline(composed ? "42" : "'$previous'"),
      meta: .init(id: "jxa", name: "JXA"),
    )
    let bytes = try JSONEncoder().encode(["scriptCommand": script])
    let payload = try #require(String(data: bytes, encoding: .utf8))
    let (_, preview) = try await fixture.previewLegacy(composed ? Fixture.legacyPayload + "," + payload : payload)
    let workflow = try #require(try preview.document.file?.workflow(at: Fixture.address))
    let row = try #require(workflow.commands.last)
    #expect(row.legacyPayload?.source.utf8.elementsEqual(payload.utf8) == true)
    #expect(row.editableInlineJXA == nil)
    #expect(!workflow.executionSupport.isRunnable)
  }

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
