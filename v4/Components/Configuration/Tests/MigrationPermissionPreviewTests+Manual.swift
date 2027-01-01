import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

extension MigrationPermissionPreviewTests {
  @Test func `restored input source provenance preserves behavior but a new destination changes it`() async throws {
    let fixture = try InlineShellApprovalTests.Fixture()
    let archive = #"""
    {"keyboardCommand":{"kind":{"inputSource":{"command":{
      "id":"inner","name":"English","inputSourceId":"fixture.old"}}},
    "meta":{"id":"input","name":"Select layout","enabled":true,"delay":25}}}
    """#
    let (_, imported) = try await fixture.previewLegacy(InlineShellApprovalTests.Fixture.legacyPayload + "," + archive)
    var file = try #require(imported.document.file)
    let address = InlineShellApprovalTests.Fixture.address
    try file.editWorkflow(at: address) { workflow in
      let meta = try #require(workflow.commands[1].content.commandMetadata)
      workflow.commands[1] = .init(
        id: "input", name: "Select layout", isEnabled: true, kind: "keyboardCommand",
        content: .inputSource(.init(inputSourceID: "fixture.old", meta: meta)), legacyPayload: .init(archive),
      )
    }
    let original = try saveManualFixture(file, at: fixture)
    let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    let publication = try await ConfigurationWriter.NativePublication(upgrading: fixture.location.url, layout: layout)
    let preview = try await MigrationPermissionPreview.prepare(
      original: original, pending: publication.document, at: fixture.location, layout: layout,
    )
    let row = try #require(preview.rows.first)
    guard case let .inputSource(old)? = row.original.orderedEffects.last,
          case let .inputSource(new)? = row.projected?.orderedEffects.last else {
      Issue.record("Missing input source effect")
      return
    }

    #expect(old.sourceCommandID == nil && new.sourceCommandID == "inner" && new.sourceName == "English")
    #expect(old.inputSourceID == new.inputSourceID && old.meta == new.meta)
    #expect(row.classification == .equivalent)

    var different = try #require(publication.document.file)
    try different.setInputSource(at: address, commandID: "input", inputSourceID: "fixture.new")
    let changed = try await MigrationPermissionPreview.prepare(
      original: original, pending: ConfigurationReader.parse(different.encoded()), at: fixture.location, layout: layout,
    )
    #expect(changed.rows.first?.classification == .changed)
  }

  @Test func `typed JXA behavior survives migration without the stored receipt`() async throws {
    let fixture = try InlineShellApprovalTests.Fixture()
    let script = Command.Script(
      kind: .appleScript(variant: .jxa), source: .inline("42"), meta: .init(id: "first", name: "Fixture"),
    )
    let payload = try #require(String(bytes: JSONEncoder().encode(["scriptCommand": script]), encoding: .utf8))
    let (_, imported) = try await fixture.previewLegacy(payload)
    let file = try #require(imported.document.file)
    let original = try saveManualFixture(file, at: fixture)
    let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    let publication = try await ConfigurationWriter.NativePublication(upgrading: fixture.location.url, layout: layout)
    let preview = try await MigrationPermissionPreview.prepare(
      original: original, pending: publication.document, at: fixture.location, layout: layout,
    )
    let row = try #require(preview.rows.first)
    #expect(preview.rows.count == 1 && row.id.kind == .manual && row.classification == .equivalent)
    #expect(row.original.isInlineJXA && row.original.existingReceiptMatches)
    #expect(row.pending?.existingReceiptMatches == false && row.projected?.existingReceiptMatches == false)
    #expect(try Data(contentsOf: fixture.location.url) == original.source)
    let projected = try ConfigurationReader.parse(preview.projectedSource)
    try projected.source.write(to: fixture.location.url, options: .atomic)
    let native = try #require(fixture.review(projected))
    #expect(native.isInlineJXA && !InlineShellApproval.isApproved(native, at: fixture.location))
    try InlineShellApproval.approve(native, at: fixture.location)
    #expect(native.isInlineJXA && InlineShellApproval.isApproved(native, at: fixture.location))
  }

  private func saveManualFixture(
    _ file: ConfigurationFile, at fixture: InlineShellApprovalTests.Fixture,
  ) throws -> ConfigurationDocument {
    var file = file
    file.requiresActivationReview = false
    let document = try ConfigurationReader.parse(file.encoded())
    try document.source.write(to: fixture.location.url)
    let review = try #require(fixture.review(document))
    struct Store: Encodable { let entries: [InlineShellApproval.Grant] }
    try JSONEncoder().encode(Store(entries: [review.grant])).write(to: fixture.sidecar)
    return document
  }
}
