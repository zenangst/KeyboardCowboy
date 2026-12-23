import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

extension InlineShellApprovalTests {
  @Test func `edited direct single migrates as shell without pinning its new bytes`() throws {
    let old = "/usr/bin/printf original"
    let source = "/bin/sh /fixture/toggle.sh"
    let payload = LegacyJSON(Fixture.legacyPayload.replacingOccurrences(of: Fixture.source, with: old))
    var script = try #require(ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload))
    script.source = .inline(source)
    let row = ConfigurationDocument.CommandRow(
      id: "first", name: "Shell", isEnabled: true, kind: "scriptCommand",
      content: .script(script), legacyPayload: payload, inlineShellRevision: UUID(),
    )
    let migrated = try #require(row.migratedNativeCommand(rows: [row]))
    #expect(migrated.legacyPayload == nil && migrated.inlineShellRevision == row.inlineShellRevision)
    #expect(migrated.nativeShell?.source == .inline(source) && migrated.nativeShell?.shellExecution == .shell)
    #expect(migrated.pinnedShell == nil && migrated.keyboardScriptDigest != nil)
    let native = try #require(migrated.nativeShell)
    #expect(migrated.editedInlineShell(native, source: old).shellExecution == .direct)
    #expect(row.migratedNativeCommand(rows: [row, row]) == nil)
  }

  @Test(arguments: [true, false])
  func `only already projected opaque shells acquire a native revision`(_ projected: Bool) async throws {
    let fixture = try Fixture()
    let payload = projected ? Fixture.legacyPayload.replacingOccurrences(
      of: #""delay":125"#, with: #""notification":"capsule""#,
    ) : Fixture.legacyPayload
    let (_, preview) = try await fixture.previewLegacy(payload)
    var file = try #require(preview.document.file)
    try file.editWorkflow(at: Fixture.address) {
      $0.commands[0] = .init(
        id: "first", name: "Shell", isEnabled: true, kind: "scriptCommand",
        content: .unsupported, legacyPayload: .init(payload),
      )
    }
    let bytes = try file.encoded()
    let before = try #require(try ConfigurationReader.parse(bytes).file?.workflow(at: Fixture.address).commands.first)
    let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(bytes, layout: layout)
    let stored = try JSONDecoder().decode(ConfigurationFile.self, from: upgraded)
    let row = try stored.workflow(at: Fixture.address).commands[0]
    #expect((row.legacyPayload == nil) == projected)
    #expect((row.nativeShell != nil) == projected)
    #expect(row.inlineShellRevision == before.inlineShellRevision)
    #expect(try await ConfigurationWriter.prepareNativeUpgrade(upgraded, layout: layout) == upgraded)
  }

  @Test(arguments: ["printf 'é'", "/usr/bin/printf  result"])
  func `shell upgrade keeps revision and execution without reusing consent`(_ source: String) async throws {
    let fixture = try Fixture()
    let payload = LegacyJSON(Fixture.legacyPayload.replacingOccurrences(of: Fixture.source, with: source))
    let script = try #require(ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload))
    let revision = UUID()
    let (_, preview) = try await fixture.previewLegacy(payload.source)
    var file = try #require(preview.document.file)
    try file.editWorkflow(at: Fixture.address) {
      $0.commands[0] = .init(
        id: "first", name: "Shell", isEnabled: true, kind: "scriptCommand",
        content: .script(script), legacyPayload: payload, inlineShellRevision: revision,
      )
    }
    file.requiresActivationReview = false
    let bytes = try file.encoded()
    try bytes.write(to: fixture.location.url)
    let before = try #require(fixture.review(ConfigurationReader.parse(bytes)))
    try InlineShellApproval.approve(before, at: fixture.location)
    #expect(InlineShellApproval.approvedSource(for: before, at: fixture.location) == source)
    let grants = try Data(contentsOf: fixture.sidecar)
    let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(bytes, layout: layout)
    try upgraded.write(to: fixture.location.url)
    let document = try ConfigurationReader.parse(upgraded)
    let row = try #require(document.file?.workflow(at: Fixture.address).commands.first)
    let review = try #require(fixture.review(document))
    #expect(document.file?.requiresActivationReview == true)
    #expect(row.legacyPayload == nil && row.inlineShellRevision == revision)
    #expect(row.nativeShell?.meta.variableName == "result")
    #expect(review.source.utf8.elementsEqual(source.utf8))
    #expect(review.usesLegacyDirectShell == before.usesLegacyDirectShell)
    #expect(try Data(contentsOf: fixture.sidecar) == grants)
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == nil)
    #expect(try await ConfigurationWriter.prepareNativeUpgrade(upgraded, layout: layout) == upgraded)
  }

  @Test func `byte distinct shell edits cannot be replaced by the archived command`() throws {
    let payload = LegacyJSON(Fixture.legacyPayload)
    var script = try #require(ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload))
    script.source = .inline("printf 'e\u{301}'")
    let row = ConfigurationDocument.CommandRow(
      id: "first", name: "Shell", isEnabled: true, kind: "scriptCommand",
      content: .script(script), legacyPayload: payload, inlineShellRevision: UUID(),
    )
    #expect(row.migratedNativeCommand() == nil)
  }
}
