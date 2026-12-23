import Commands
@testable import Configuration
import CryptoKit
import Foundation
import KeyCodeSystem
import Testing

extension InlineShellApprovalTests {
  @Test func `approval is separate and revocation preserves other rows`() async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first", "second"])
    let first = try #require(fixture.review(document))
    let second = try #require(fixture.review(document, "second"))
    #expect(InlineShellApproval.approvedSource(for: first, at: fixture.location) == nil)

    let location = fixture.location
    async let approveFirst: Void = InlineShellApproval.approve(first, at: location)
    async let approveSecond: Void = InlineShellApproval.approve(second, at: location)
    _ = try await (approveFirst, approveSecond)
    #expect(try Data(contentsOf: fixture.location.url) == document.source)
    #expect(InlineShellApproval.approvedSource(for: first, at: fixture.location) == first.source)
    #expect(InlineShellApproval.approvedSource(for: second, at: fixture.location) == second.source)

    try InlineShellApproval.revoke(first, at: fixture.location)
    #expect(InlineShellApproval.approvedSource(for: first, at: fixture.location) == nil)
    #expect(InlineShellApproval.approvedSource(for: second, at: fixture.location) == second.source)
    try InlineShellApproval.revoke(second, at: fixture.location)
    try InlineShellApproval.approve(first, at: fixture.location)
    #expect(InlineShellApproval.approvedSource(for: first, at: fixture.location) == first.source)
  }

  @Test func `changes invalidate stale reviews and edit revert needs new consent`() async throws {
    let fixture = try Fixture()
    let original = try await fixture.enroll(["first", "second"])
    let first = try #require(fixture.review(original))
    let second = try #require(fixture.review(original, "second"))
    try InlineShellApproval.approve(first, at: fixture.location)
    try InlineShellApproval.approve(second, at: fixture.location)

    let edited = try await fixture.edit(original, to: "printf 'e\u{301}'")
    let changed = try #require(fixture.review(edited))
    #expect(first.source == changed.source)
    #expect(Data(first.source.utf8) != Data(changed.source.utf8))
    #expect(InlineShellApproval.approvedSource(for: changed, at: fixture.location) == nil)
    #expect(InlineShellApproval.approvedSource(for: second, at: fixture.location) == nil)
    #expect(throws: (any Error).self) { try InlineShellApproval.approve(first, at: fixture.location) }
    #expect(throws: (any Error).self) { try InlineShellApproval.revoke(second, at: fixture.location) }
    let unchanged = try #require(fixture.review(edited, "second"))
    #expect(InlineShellApproval.approvedSource(for: unchanged, at: fixture.location) == second.source)

    let reverted = try await fixture.edit(edited, to: first.source)
    let needsReview = try #require(fixture.review(reverted))
    #expect(InlineShellApproval.approvedSource(for: needsReview, at: fixture.location) == nil)
    try InlineShellApproval.approve(needsReview, at: fixture.location)
    #expect(InlineShellApproval.approvedSource(for: needsReview, at: fixture.location) == first.source)
  }

  @Test func `an opaque legacy payload cannot inherit consent or be edited as shell`() async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first"])
    let native = try #require(fixture.review(document))
    let originalFile = try #require(document.file)
    let nonce = try #require(originalFile.workflow(at: Fixture.address).commands.first?.inlineShellRevision)
    try InlineShellApproval.approve(native, at: fixture.location)
    try FileManager.default.removeItem(at: fixture.location.url)

    let legacy = fixture.home.appending(path: "legacy.json")
    try Data(#"""
    [{"id":"config","name":"Configuration","groups":[{"id":"group","name":"Group","workflows":[
      {"id":"workflow","name":"Workflow","commands":[{"scriptCommand":{
        "kind":"sh","source":{"inline":{"_0":"printf 'é'"}},"meta":{"id":"first","name":"Shell","enabled":true},
        "inlineShellRevision":"\#(nonce.uuidString)"
      }}]}
    ]}]}]
    """#.utf8).write(to: legacy)
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    let saved = try ConfigurationWriter.saveImport(imported, at: fixture.location, approveAll: true)
    let file = try #require(saved.file)
    let row = try #require(file.workflow(at: Fixture.address).commands.first)
    #expect(row.id == "first")
    #expect(row.legacyPayload != nil)
    #expect(row.inlineShellRevision == nil)
    #expect(fixture.review(saved) == nil)
    #expect(InlineShellApproval.approvedSource(for: native, at: fixture.location) == nil)
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try await fixture.edit(saved, to: native.source)
    }

    var replacement = originalFile
    try replacement.editWorkflow(at: Fixture.address) {
      $0.commands[0].legacyPayload = row.legacyPayload
    }
    #expect(try fixture.review(ConfigurationReader.parse(replacement.encoded())) == nil)
  }

  @Test func `native import preserves literal source with independent consent on edit rekey and reimport`(
  ) async throws {
    let fixture = try Fixture()
    let (browse, preview) = try await fixture.previewLegacy()
    #expect(browse.configurations[0].groups[0].workflows[0].commands[0].inlineShellRevision == nil)
    let imported = try ConfigurationWriter.saveImport(preview, at: fixture.location, approveAll: true)
    let row = try #require(imported.file?.workflow(at: Fixture.address).commands.first)
    let shell = try #require(row.editableLiteralInlineShell)
    let nonce = try #require(row.inlineShellRevision)
    #expect(Data(shell.source.utf8) == Data(Fixture.source.utf8))
    #expect(row.legacyPayload == nil && shell.command.shellExecution == .shell)
    #expect(shell.command.meta.delay == 125)
    #expect(shell.command.meta.variableName == "result")
    let review = try #require(fixture.review(imported))
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == nil)
    try InlineShellApproval.approve(review, at: fixture.location)

    let same = try await fixture.edit(imported, to: shell.source)
    #expect(same.source == imported.source)
    let changed = try await fixture.edit(same, to: "printf 'edited'")
    let changedRow = try #require(changed.file?.workflow(at: Fixture.address).commands.first)
    #expect(changedRow.legacyPayload == nil)
    #expect(changedRow.inlineShellRevision != nonce)
    let edited = try #require(fixture.review(changed))
    #expect(InlineShellApproval.approvedSource(for: edited, at: fixture.location) == nil)
    try InlineShellApproval.approve(edited, at: fixture.location)

    let duplicate = try await ConfigurationWriter.prepareEdit(in: changed) {
      try $0.duplicateWorkflow(at: Fixture.address, withID: "copy")
    }
    try ConfigurationWriter.save(duplicate, at: fixture.location)
    let copyAddress = ConfigurationWriter.WorkflowAddress(
      configurationID: "config",
      groupID: "group",
      workflowID: "copy",
    )
    let copiedRow = try #require(duplicate.document.file?.workflow(at: copyAddress).commands.first)
    #expect(copiedRow.id != changedRow.id)
    #expect(copiedRow.inlineShellRevision != changedRow.inlineShellRevision)
    #expect(copiedRow.legacyPayload == nil)
    let copy = try #require(InlineShellApproval.review(
      in: duplicate.document, at: fixture.location, workflow: copyAddress, commandID: copiedRow.id,
    ))
    #expect(InlineShellApproval.approvedSource(for: copy, at: fixture.location) == nil)

    try FileManager.default.removeItem(at: fixture.location.url)
    let (_, reimport) = try await fixture.previewLegacy(
      Fixture.legacyPayload.replacingOccurrences(of: Fixture.source, with: edited.source),
    )
    let savedAgain = try ConfigurationWriter.saveImport(reimport, at: fixture.location, approveAll: true)
    let fresh = try #require(savedAgain.file?.workflow(at: Fixture.address).commands.first)
    #expect(fresh.inlineShellRevision != changedRow.inlineShellRevision)
    let freshReview = try #require(fixture.review(savedAgain))
    #expect(freshReview.source == edited.source)
    #expect(InlineShellApproval.approvedSource(for: freshReview, at: fixture.location) == nil)
  }

  @Test(arguments: [
    #"{"path":{"_0":"relative-fixture.sh"}}"#,
    #"{"path":{"_0":"/before\u0000after"}}"#,
    #"{"inline":{"_0":" "}}"#,
    #"{"inline":{"_0":"before\u0000after"}}"#,
    #"{"inline":{"_0":"printf '$SELECTED_TEXT'"}}"#,
    #"{"inline":{"_0":"printf '$SELECTED_TEXT_SUFFIX'"}}"#,
    #"{"inline":{"_0":"printf '\\$PASTEBOARD2'"}}"#,
    #"{"inline":{"_0":"printf '\\$PASTEBOARD'"}}"#,
    #"{"inline":{"_0":"printf '$LAST_KEY_CODE'"}}"#,
    ##"{"inline":{"_0":"#!/usr/bin/osascript -l JavaScript\nno-op"}}"##,
    #"{"inline":{"_0":"ok","_0":"duplicate"}}"#,
    #"{"inline":{"_0":"ok","extra":"unknown"}}"#,
  ])
  func `unsupported legacy sources stay opaque`(source: String) async throws {
    let fixture = try Fixture()
    let payload = Fixture.legacyPayload.replacingOccurrences(of: Fixture.legacySource, with: source)
    let (_, preview) = try await fixture.previewLegacy(payload)
    let row = try #require(preview.document.file?.workflow(at: Fixture.address).commands.first)
    #expect(row.inlineShellRevision == nil)
    #expect(row.legacyPayload?.source == payload)
    #expect(row.editableLiteralInlineShell == nil)
    #expect(fixture.review(preview.document) == nil)
  }

  @Test(arguments: [#""notification":"future""#, #""unknown":true"#, #""enabled":true"#])
  func `incompatible legacy metadata stays opaque`(field: String) async throws {
    let fixture = try Fixture()
    let payload = Fixture.legacyPayload.replacingOccurrences(of: #""delay":125"#, with: field)
    let (_, preview) = try await fixture.previewLegacy(payload)
    let row = try #require(preview.document.file?.workflow(at: Fixture.address).commands.first)
    #expect(row.inlineShellRevision == nil)
    #expect(row.legacyPayload?.source == payload)
  }

  @Test func `a supported shell shebang and ordinary environment reference stay literal`() async throws {
    let fixture = try Fixture()
    let payload = Fixture.legacyPayload.replacingOccurrences(
      of: Fixture.legacySource, with: ##"{"inline":{"_0":"#!/bin/sh\nprintf '%s' \"$HOME\""}}"##,
    )
    let (_, preview) = try await fixture.previewLegacy(payload)
    let review = try #require(fixture.review(preview.document))
    #expect(review.source == "#!/bin/sh\nprintf '%s' \"$HOME\"")

    let (_, jxa) = try await fixture.previewLegacy(
      payload.replacingOccurrences(of: #""sh""#, with: #"{"appleScript":{"variant":"jxa"}}"#),
    )
    #expect(fixture.review(jxa.document) == nil)
  }

  @Test(arguments: [
    (#"printf '%s' "$FILEPATH""#, true), ("printf '%s' $FILEPATH_SUFFIX", false),
    ("printf '%s' '$FILEPATH'", false), (#"printf '%s' \$FILEPATH"#, false), (#"printf '%s' "\$FILEPATH""#, false),
    ("cat <<'EOF'\n$FILEPATH\nEOF", false), ("cat <<EOF\n'$FILEPATH'\nEOF", true),
    ("cat <\\\n<'EOF'\n$FILEPATH\nEOF", false), ("cat <\\\n<EOF\n'$FILEPATH'\nEOF", true),
    ("cat <<-\\\n  'EOF'\n\t$FILEPATH\n\tEOF", false), ("cat <<-\\\n  EOF\n\t'$FILEPATH'\n\tEOF", true),
    ("cat <<EOF\nok\nE\\\nOF\necho '$FILEPATH'", false), ("cat <<EOF\n'$FILEPATH'\nE\\\nOF", true),
    ("printf '%s' $FILE\\\nPATH_SUFFIX", false), ("printf '%s' \"$FI\\\nLEPATH\"", true),
    (#"echo "`printf '%s' '$FILEPATH'`""#, false), (#"echo "`printf '%s' "$FILEPATH"`""#, true),
  ])
  func `plans context-variable shell only with a distinct approval policy`(
    source: String,
    needsContext: Bool,
  ) async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first"])
    let updated = try await fixture.edit(document, to: source)
    let review = try #require(fixture.review(updated))
    try InlineShellApproval.approve(review, at: fixture.location)
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == source)
    let store = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.sidecar)) as? [String: Any])
    let entries = try #require(store["entries"] as? [[String: Any]])
    let policy = needsContext ? "context-environment" : "no-host-interpolation"
    #expect(entries.first?["policy"] as? String == "literal-inline-shell/\(policy)/v1")
  }
}
