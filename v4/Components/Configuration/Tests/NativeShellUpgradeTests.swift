import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

extension InlineShellApprovalTests {
  @MainActor @Test func `publication preserves five edited shell previews without granting them`() async throws {
    let fixture = try Fixture()
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let source = "printf 'edited fixture'"
    let archived = Fixture.legacyPayload.replacingOccurrences(of: Fixture.source, with: "/usr/bin/printf old")
    let payload = LegacyJSON(archived)
    var script = try #require(ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload))
    script.source = .inline(source)
    let rows = ["a", "s", "d", "f", "g"].map { key in
      let chord = #"{"key":"\#(key)","modifiers":["r@","fn"]}"#
      let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[\#(chord)]}}"#
      let row = ConfigurationDocument.CommandRow(
        id: "first", name: "Shell", isEnabled: true, kind: "scriptCommand",
        content: .script(script), legacyPayload: payload, inlineShellRevision: UUID(),
      )
      return ConfigurationDocument.Workflow(
        id: key, name: key, isEnabled: true, commands: [row], execution: "serial", trigger: .init(trigger),
      )
    }
    let group = ConfigurationDocument.Group(
      id: "group", name: "Group", symbol: "", color: "", isEnabled: true, workflows: rows,
    )
    let configuration = ConfigurationDocument.Configuration(id: "config", name: "Configuration", groups: [group])
    let original = ConfigurationFile(configurations: [configuration], requiresActivationReview: false)
    try original.encoded().write(to: fixture.location.url)
    let before = try ConfigurationReader.load(from: fixture.location.url)
    let prior = original.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    #expect(prior.count == 5)
    let receipts = try rows.map { row in
      let grant = try #require(shellReview(before, row.id, fixture)).grant
      guard row.id == "g" else { return grant }

      return InlineShellApproval.Grant(
        key: grant.key, nonce: UUID(), sourceDigest: grant.sourceDigest, policy: grant.policy,
        fingerprint: grant.fingerprint, allowedBundles: grant.allowedBundles, excludedBundles: grant.excludedBundles,
      )
    }
    try await verifyEditedShellPublication(fixture, layout: layout, prior: prior, receipts: receipts)
  }

  @MainActor private func verifyEditedShellPublication(
    _ fixture: Fixture, layout: KeyCodeSystem.Layout.ShortcutLookup,
    prior: [String: ConfigurationFile.ImportedKeyboardRoute], receipts: [InlineShellApproval.Grant],
  ) async throws {
    struct Store: Encodable { let entries: [InlineShellApproval.Grant] }
    let bytes = try JSONEncoder().encode(Store(entries: receipts))
    let sidecar = InlineShellApproval.keyboardApprovalURL(at: fixture.location)
    try bytes.write(to: sidecar)
    let before = try ConfigurationReader.load(from: fixture.location.url)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: before, at: fixture.location).count == 4)
    let pending = try await ConfigurationWriter.NativePublication(upgrading: fixture.location.url, layout: layout)
    #expect(pending.document.file?.requiresActivationReview == true)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending.document).document
    let file = try #require(approved.file)
    let proposals = file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    for id in prior.keys.sorted() {
      #expect(proposals[id] == prior[id], "\(id) lost its existing preview")
      let old = try #require(shellReview(before, id, fixture))
      let upgraded = shellReview(approved, id, fixture)
      #expect(upgraded?.source == old.source && upgraded?.usesLegacyDirectShell == old.usesLegacyDirectShell)
      #expect(upgraded?.grant.nonce == old.grant.nonce)
    }
    try approved.source.write(to: fixture.location.url)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: approved, at: fixture.location).isEmpty)
    #expect(try Data(contentsOf: sidecar) == bytes)
    #expect(!FileManager.default.fileExists(atPath: fixture.sidecar.path))
    try verifyEditedShellClaimInvalidation(file, layout: layout)
  }

  private func verifyEditedShellClaimInvalidation(
    _ file: ConfigurationFile, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "a")
    let oldSource = try #require(try file.workflow(at: address).commands.first?.editableLiteralInlineShell?.source)
    var edited = file
    try edited.setLiteralInlineShellSource("printf changed", commandID: "first", at: address)
    try edited.setLiteralInlineShellSource(oldSource, commandID: "first", at: address)
    edited.requiresActivationReview = false
    let editedProposals = edited.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    #expect(editedProposals["a"] == nil && editedProposals.count == 4)

    var rekeyed = file
    try rekeyed.editWorkflow(at: address) { $0.keyboardBinding?.shortcuts[0].key = "h" }
    let rekeyedProposals = rekeyed.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    #expect(rekeyedProposals["a"] == nil && rekeyedProposals.count == 4)
  }

  @MainActor private func shellReview(
    _ document: ConfigurationDocument, _ id: String, _ fixture: Fixture,
  ) -> InlineShellApproval.Review? {
    InlineShellApproval.keyboardReview(
      in: document, at: fixture.location,
      workflow: .init(configurationID: "config", groupID: "group", workflowID: id), commandID: "first",
    )
  }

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
