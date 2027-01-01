@testable import Configuration
import CryptoKit
import Foundation
import KeyCodeSystem
import Testing

@MainActor
struct SchemaBoundReceiptTests {
  typealias Approval = InlineShellApproval
  typealias Writer = ConfigurationWriter
  typealias Fixture = InlineShellApprovalTests.Fixture

  private let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"a","modifiers":["fn"]}]}}"#

  private enum LayoutFailure: Error { case unavailable }

  @Test(arguments: [(1, false), (2, false), (1, true), (2, true)])
  func `only matching schema durable keyboard receipts require layout`(schema: Int, tagged: Bool) async throws {
    let fixture = try Fixture()
    let (_, imported) = try await fixture.previewLegacy()
    var file = try #require(imported.document.file)
    try file.editWorkflow(at: Fixture.address) { $0.commands.removeAll() }
    try file.appendInlineShell("printf fixture", at: Fixture.address)
    file.schemaVersion = schema
    file.requiresActivationReview = false
    let document = try ConfigurationReader.parse(file.encoded())
    let location = fixture.location
    try document.source.write(to: location.url)
    let command = try #require(try file.workflow(at: Fixture.address).commands.first?.id)
    let manual = try #require(fixture.review(document, command))
    var entry = manual.grant
    entry.durableID = UUID()
    entry.policy = "follows-editor-edits/v1/" + (tagged ? "schema-2/" : "") + entry.policy
    let store = Approval.keyboardApprovalURL(at: location)
    let bytes = try JSONEncoder().encode(Approval.Store(entries: [entry], revision: UUID()))
    try bytes.write(to: store)

    if tagged == (schema == ConfigurationFile.nativeVersion) {
      #expect(throws: LayoutFailure.unavailable) {
        try Approval.editorTrust(in: document, at: location) { throw LayoutFailure.unavailable }
      }
      let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
      let trust = try Approval.editorTrust(in: document, at: location) { layout }
      #expect(trust.layout?.fingerprint == layout.fingerprint && trust.keyboard.revision == bytes)
    } else {
      let trust = try Approval.editorTrust(in: document, at: location) { throw LayoutFailure.unavailable }
      #expect(trust.layout == nil && trust.keyboard.revision == bytes)
      let draft = try await Writer.prepareEdit(in: document) {
        try $0.editWorkflow(at: Fixture.address) { $0.name = "Renamed" }
      }
      let edit = try await Writer.prepareEditorEdit(draft, in: document, at: location, trust: trust)
      #expect(try Writer.saveEditorEdit(edit, at: location))
      #expect(try Data(contentsOf: store) == bytes)
    }
    #expect(try Data(contentsOf: store) == bytes)
    let saved = try ConfigurationReader.load(from: location.url)
    let review = try #require(fixture.review(saved, command))
    let removal = Approval.keyboardRevocationReview(review)
    #expect(Approval.followsEditorEdits(removal, at: location))
    try Approval.setApproval(false, for: removal, at: location, expectedStoreRevision: bytes)
    #expect(!Approval.followsEditorEdits(removal, at: location))
    #expect(try Approval.grants(from: Data(contentsOf: store)).isEmpty)
  }

  @Test(arguments: [false, true])
  func `only newly authorized schema two receipts match at the same path`(executable: Bool) async throws {
    let fixture = try Fixture()
    let path = fixture.home.appending(path: "inert-helper")
    try Data("#!/bin/sh\n# inert fixture\n".utf8).write(to: path)
    let payload = executable ? Fixture.legacyPayload.replacingOccurrences(
      of: Fixture.legacySource, with: #"{"path":{"_0":"\#(path.path)"}}"#,
    ) : Fixture.legacyPayload
    let (_, imported) = try await fixture.previewLegacy(payload, trigger: trigger)
    var file = try #require(imported.document.file)
    file.requiresActivationReview = false
    let original = try ConfigurationReader.parse(file.encoded())
    let location = fixture.location
    try original.source.write(to: location.url)
    let legacy = try reviews(original, fixture: fixture, command: "first")
    try Approval.approve(legacy.manual, at: location)
    try Approval.approve(legacy.keyboard, at: location)
    let stores = [fixture.sidecar, Approval.keyboardApprovalURL(at: location)]
    let oldBytes = try stores.map { try Data(contentsOf: $0) }
    #expect(try Approval.grants(from: oldBytes[0]) == [legacy.manual.grant])
    #expect(try Approval.grants(from: oldBytes[1]) == [legacy.keyboard.grant])
    try #require(Approval.isApproved(legacy.manual, at: location) && Approval.isApproved(legacy.keyboard, at: location))

    let preview = try await Writer.prepareNativeMigrationReview(original, at: location).permissions
    let native = try ConfigurationReader.parse(preview.projectedSource)
    try #require(native.file?.schemaVersion == ConfigurationFile.nativeVersion)
    try native.source.write(to: location.url, options: .atomic)
    let current = try reviews(native, fixture: fixture, command: "first")
    #expect(!Approval.isApproved(current.manual, at: location))
    #expect(!Approval.isApproved(current.keyboard, at: location))
    #expect(Approval.approvedKeyboardReviews(in: native, at: location).isEmpty)
    #expect(try stores.map { try Data(contentsOf: $0) } == oldBytes)

    try original.source.write(to: location.url, options: .atomic)
    #expect(Approval.isApproved(legacy.manual, at: location))
    #expect(Approval.isApproved(legacy.keyboard, at: location))
    #expect(try stores.map { try Data(contentsOf: $0) } == oldBytes)
    try verifyNativeEnrollment(native, original: original, fixture: fixture, executable: executable ? path : nil)
  }

  private func verifyNativeEnrollment(
    _ native: ConfigurationDocument, original: ConfigurationDocument, fixture: Fixture, executable: URL?,
  ) throws {
    let location = fixture.location
    try native.source.write(to: location.url, options: .atomic)
    let current = try reviews(native, fixture: fixture, command: "first")
    let keyboardURL = Approval.keyboardApprovalURL(at: location)
    for (review, store) in [(current.manual, fixture.sidecar), (current.keyboard, keyboardURL)] {
      // The untagged value is what the previous native writer would have saved.
      let untagged = Approval.Store(entries: [review.grant], revision: UUID())
      try JSONEncoder().encode(untagged).write(to: store, options: .atomic)
      #expect(!Approval.isApproved(review, at: location))
    }
    if let executable {
      try #require(current.manual.executableShellArguments == [executable.path])
      try #require(current.keyboard.executableShellArguments == [executable.path])
      #expect(!Approval.canFollowEditorEdits(current.manual) && !Approval.canFollowEditorEdits(current.keyboard))
    }
    try Approval.approve(current.manual, at: location)
    #expect(Approval.isApproved(current.manual, at: location))
    #expect(!Approval.isApproved(current.keyboard, at: location))
    try Approval.approve(current.keyboard, at: location)
    let pinned = try #require(Approval.approvedKeyboardReviews(in: native, at: location)[Fixture.address.workflowID])
    #expect(Approval.isApproved(pinned, at: location))
    if let executable {
      try Data("#!/bin/sh\n# changed fixture\n".utf8).write(to: executable, options: .atomic)
      #expect(Approval.isApproved(current.manual, at: location) && Approval.isApproved(pinned, at: location))
    }
    try original.source.write(to: location.url, options: .atomic)
    let legacy = try reviews(original, fixture: fixture, command: "first")
    #expect(!Approval.isApproved(legacy.manual, at: location))
    #expect(!Approval.isApproved(legacy.keyboard, at: location))
    try native.source.write(to: location.url, options: .atomic)
    try Approval.revoke(Approval.keyboardRevocationReview(current.manual), at: location)
    #expect(!Approval.isApproved(pinned, at: location) && Approval.isApproved(current.manual, at: location))
    try Approval.revoke(current.manual, at: location)
    #expect(!Approval.isApproved(current.manual, at: location))
  }

  @Test func `durable authorization does not cross schema and native manual renewal still works`() async throws {
    let fixture = try Fixture()
    let (_, imported) = try await fixture.previewLegacy(trigger: trigger)
    var file = try #require(imported.document.file)
    try file.editWorkflow(at: Fixture.address) { $0.commands.removeAll() }
    try file.appendInlineShell("printf fixture", at: Fixture.address)
    file.requiresActivationReview = false
    let command = try #require(try file.workflow(at: Fixture.address).commands.first?.id)
    let original = try ConfigurationReader.parse(file.encoded())
    let location = fixture.location
    try original.source.write(to: location.url)
    let legacy = try reviews(original, fixture: fixture, command: command)
    for review in [legacy.manual, legacy.keyboard] {
      try Approval.setApproval(true, for: review, at: location, expectedStoreRevision: nil, followsEditorEdits: true)
    }
    let stores = [fixture.sidecar, Approval.keyboardApprovalURL(at: location)]
    let oldBytes = try stores.map { try Data(contentsOf: $0) }
    let review = try await Writer.prepareNativeMigrationReview(original, at: location)
    let projected = try ConfigurationReader.parse(review.permissions.projectedSource)
    try projected.source.write(to: location.url, options: .atomic)
    let current = try reviews(projected, fixture: fixture, command: command)
    for proposal in [current.manual, current.keyboard] {
      #expect(!Approval.isApproved(proposal, at: location))
      // An old opt-in remains visible for revocation, without granting execution.
      #expect(Approval.followsEditorEdits(proposal, at: location))
    }
    var untagged = current.keyboard.grant
    untagged.fingerprint = nil
    let digest = Data(SHA256.hash(data: projected.source))
    untagged.documentDigest = digest
    #expect(!Approval.storedGrantMatches(untagged, review: current.keyboard, documentDigest: digest))
    #expect(try stores.map { try Data(contentsOf: $0) } == oldBytes)
    try await verifyNativeRenewal(projected, command: command, fixture: fixture, oldBytes: oldBytes)
  }

  private func verifyNativeRenewal(
    _ projected: ConfigurationDocument, command: String, fixture: Fixture, oldBytes: [Data],
  ) async throws {
    let location = fixture.location
    let stores = [fixture.sidecar, Approval.keyboardApprovalURL(at: location)]
    let draft = try await Writer.prepareEdit(in: projected) {
      try $0.editWorkflow(at: Fixture.address) {
        $0.keyboardBinding = nil
        $0.commands[0].keyboardScriptDigest = nil
      }
    }
    let trust = try Approval.editorTrust(in: projected, at: location)
    let cleared = try await Writer.prepareEditorEdit(draft, in: projected, at: location, trust: trust)
    #expect(try Writer.saveEditorEdit(cleared, at: location))
    #expect(try stores.map { try Data(contentsOf: $0) } == oldBytes)
    let native = try #require(fixture.review(cleared.document, command))
    try #require(Approval.canFollowEditorEdits(native))
    try Approval.setApproval(
      true, for: native, at: location, expectedStoreRevision: oldBytes[0], followsEditorEdits: true,
    )
    let currentTrust = try Approval.editorTrust(in: cleared.document, at: location)
    let edit = try await Writer.prepareShellEdit(
      workflow: Fixture.address, commandID: command, source: "printf edited", trust: currentTrust, renew: true,
    )
    #expect(edit.renewsManual && !edit.renewsKeyboard)
    #expect(try Writer.saveEditorEdit(edit, at: location))
    let edited = try #require(fixture.review(edit.document, command))
    #expect(Approval.isApproved(edited, at: location) && Approval.followsEditorEdits(edited, at: location))
    #expect(try Data(contentsOf: stores[1]) == oldBytes[1])
    try Approval.revoke(edited, at: location)
    #expect(!Approval.isApproved(edited, at: location) && !Approval.followsEditorEdits(edited, at: location))
  }

  private func reviews(
    _ document: ConfigurationDocument, fixture: Fixture, command: String,
  ) throws -> (manual: Approval.Review, keyboard: Approval.Review) {
    let manual = try #require(fixture.review(document, command))
    let keyboard = try #require(Approval.keyboardReview(
      in: document, at: fixture.location, workflow: Fixture.address, commandID: command,
    ))
    return (manual, keyboard)
  }
}
