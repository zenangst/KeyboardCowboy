@testable import Configuration
import CryptoKit
import FileSystem
import Foundation
import KeyCodeSystem
import Testing

@MainActor
struct InlineShellApprovalDurableReceiptTests {
  @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
  func `only opted-in lanes need an exact saved document`(manualDurable: Bool, keyboardDurable: Bool) async throws {
    let fixture = try await Fixture()
    let manual = try fixture.review()
    let keyboard = try fixture.review(keyboard: true)
    #expect(InlineShellApproval.canFollowEditorEdits(manual))
    #expect(InlineShellApproval.canFollowEditorEdits(keyboard))
    try fixture.enroll(manual, durable: manualDurable)
    #expect(InlineShellApproval.isApproved(manual, at: fixture.location))
    #expect(!InlineShellApproval.isApproved(keyboard, at: fixture.location))
    try fixture.enroll(keyboard, durable: keyboardDurable)
    #expect(InlineShellApproval.isApproved(keyboard, at: fixture.location))
    #expect(try fixture.armed(in: fixture.document).count == 1)
    let original = try Data(contentsOf: fixture.location.url)
    #expect(original == fixture.document.source)
    try fixture.verifyReceipt(manual, follows: manualDurable)
    try fixture.verifyReceipt(keyboard, follows: keyboardDurable)

    let changed = try ConfigurationReader.parse(original + Data("\n".utf8))
    try changed.source.write(to: fixture.location.url, options: .atomic)
    let nextManual = try fixture.review(in: changed)
    let nextKeyboard = try fixture.review(in: changed, keyboard: true)
    #expect(InlineShellApproval.followsEditorEdits(nextManual, at: fixture.location) == manualDurable)
    #expect(InlineShellApproval.followsEditorEdits(nextKeyboard, at: fixture.location) == keyboardDurable)
    #expect(InlineShellApproval.isApproved(nextManual, at: fixture.location) != manualDurable)
    #expect(InlineShellApproval.isApproved(nextKeyboard, at: fixture.location) != keyboardDurable)
    #expect(try fixture.armed(in: changed).isEmpty == keyboardDurable)
  }

  @Test(arguments: [false, true])
  func `revoking a stale receipt removes its opt-in and every mutation rotates the store`(keyboard: Bool) async throws {
    let fixture = try await Fixture()
    let review = try fixture.review(keyboard: keyboard)
    try fixture.enroll(review, durable: true)
    let store = fixture.storeURL(keyboard: keyboard)
    let firstBytes = try Data(contentsOf: store)
    let first = try JSONDecoder().decode(InlineShellApproval.Store.self, from: firstBytes)
    let firstID = try #require(first.entries.first?.durableID)

    let stale = try ConfigurationReader.parse(fixture.document.source + Data("\n".utf8))
    try stale.source.write(to: fixture.location.url, options: .atomic)
    let current = try fixture.review(in: stale, keyboard: keyboard)
    #expect(!InlineShellApproval.isApproved(current, at: fixture.location))
    #expect(InlineShellApproval.followsEditorEdits(current, at: fixture.location))
    try InlineShellApproval.setApproval(false, for: current, at: fixture.location, expectedStoreRevision: firstBytes)
    #expect(!InlineShellApproval.followsEditorEdits(current, at: fixture.location))
    let revoked = try JSONDecoder().decode(InlineShellApproval.Store.self, from: Data(contentsOf: store))
    #expect(revoked.entries.isEmpty && revoked.revision != nil && revoked.revision != first.revision)

    try fixture.enroll(current, durable: true)
    let next = try JSONDecoder().decode(InlineShellApproval.Store.self, from: Data(contentsOf: store))
    #expect(next.entries.first?.durableID != firstID)
    #expect(next.revision != revoked.revision)
    #expect(throws: FileSystem.RevisionedFile.Failure.conflict) {
      try InlineShellApproval.setApproval(false, for: current, at: fixture.location, expectedStoreRevision: firstBytes)
    }
    try fixture.enroll(current, durable: false)
    #expect(InlineShellApproval.isApproved(current, at: fixture.location))
    #expect(!InlineShellApproval.followsEditorEdits(current, at: fixture.location))
  }

  @Test func `the versioned durable policy cannot fall back to an older keyboard receipt`() async throws {
    let fixture = try await Fixture()
    let keyboard = try fixture.review(keyboard: true)
    try fixture.enroll(keyboard, durable: true)
    let bytes = try Data(contentsOf: fixture.storeURL(keyboard: true))
    let durable = try #require(try InlineShellApproval.grants(from: bytes).first)
    var legacy = keyboard.grant
    legacy.fingerprint = nil
    legacy.documentDigest = durable.documentDigest
    #expect(InlineShellApproval.storedGrantMatches(
      legacy, review: keyboard, documentDigest: Data(SHA256.hash(data: fixture.document.source)),
    ))

    // An old decoder ignores both durable fields but still compares the exact stored policy.
    var oldDecoded = durable
    oldDecoded.durableID = nil
    oldDecoded.durableLayout = nil
    #expect(oldDecoded != keyboard.grant && oldDecoded != legacy)

    let armed = try #require(try fixture.armed(in: fixture.document)[FixtureFiles.address.workflowID])
    try fixture.enroll(keyboard, durable: false)
    #expect(!InlineShellApproval.isApproved(armed, at: fixture.location))
    #expect(InlineShellApproval.isApproved(keyboard, at: fixture.location))
  }

  @Test func `migration preview shows current durable lanes without transferring them`() async throws {
    let fixture = try await Fixture()
    try fixture.enroll(fixture.review(), durable: true)
    try fixture.enroll(fixture.review(keyboard: true), durable: true)
    let publication = try await ConfigurationWriter.NativePublication(
      upgrading: fixture.location.url, layout: fixture.layout,
    )
    let preview = try await MigrationPermissionPreview.prepare(
      original: fixture.document, pending: publication.document, at: fixture.location, layout: fixture.layout,
    )
    #expect(Set(preview.rows.map(\.id.kind)) == [.manual, .keyboard])
    #expect(preview.rows.allSatisfy { $0.original.existingReceiptMatches && $0.original.receipt.durableID != nil })
    #expect(preview.rows.allSatisfy { $0.projected?.existingReceiptMatches != true })
    #expect(try Data(contentsOf: fixture.location.url) == fixture.document.source)
  }

  @Test func `a removed keyboard route can still be revoked by command address`() async throws {
    let fixture = try await Fixture()
    try fixture.enroll(fixture.review(), durable: false)
    try fixture.enroll(fixture.review(keyboard: true), durable: true)
    var file = try #require(fixture.document.file)
    try file.editWorkflow(at: FixtureFiles.address) { $0.trigger = nil }
    let changed = try ConfigurationReader.parse(file.encoded())
    try changed.source.write(to: fixture.location.url, options: .atomic)
    let manual = try fixture.review(in: changed)
    let removal = InlineShellApproval.keyboardRevocationReview(manual)
    #expect(try fixture.armed(in: changed).isEmpty)
    #expect(InlineShellApproval.followsEditorEdits(removal, at: fixture.location))
    #expect(!InlineShellApproval.isApproved(removal, at: fixture.location))
    #expect(throws: InlineShellApproval.Failure.invalidStore) {
      try InlineShellApproval.approve(removal, at: fixture.location)
    }
    let bytes = try Data(contentsOf: fixture.storeURL(keyboard: true))
    try InlineShellApproval.setApproval(false, for: removal, at: fixture.location, expectedStoreRevision: bytes)
    #expect(!InlineShellApproval.followsEditorEdits(removal, at: fixture.location))
    #expect(InlineShellApproval.isApproved(manual, at: fixture.location))
  }

  @Test func `durability requires active literal source without migration evidence`() async throws {
    let fixture = try await Fixture()
    var file = try #require(fixture.document.file)
    file.requiresActivationReview = true
    let pending = try fixture.review(in: ConfigurationReader.parse(file.encoded()))
    #expect(!InlineShellApproval.canFollowEditorEdits(pending))
    file.requiresActivationReview = false

    file.schemaVersion = ConfigurationFile.nativeVersion
    try file.editWorkflow(at: FixtureFiles.address) { $0.trigger = nil }
    let pinned = try fixture.review(in: ConfigurationReader.parse(file.encoded()))
    #expect(!InlineShellApproval.canFollowEditorEdits(pinned))
    try file.editWorkflow(at: FixtureFiles.address) { $0.commands[0].keyboardScriptDigest = nil }
    let native = try fixture.review(in: ConfigurationReader.parse(file.encoded()))
    #expect(InlineShellApproval.canFollowEditorEdits(native))

    try file.editWorkflow(at: FixtureFiles.address) { $0.commands[0].migratedShellClaimDigest = Data([0]) }
    let migration = try fixture.review(in: ConfigurationReader.parse(file.encoded()))
    #expect(!InlineShellApproval.canFollowEditorEdits(migration))

    try file.editWorkflow(at: FixtureFiles.address) { $0.commands.removeAll() }
    try file.appendShell("/fixture/executable", executable: true, at: FixtureFiles.address)
    file.requiresActivationReview = false
    let pathDocument = try ConfigurationReader.parse(file.encoded())
    try pathDocument.source.write(to: fixture.location.url, options: .atomic)
    let row = try #require(file.workflow(at: FixtureFiles.address).commands.first)
    let path = try #require(fixture.files.review(pathDocument, row.id))
    #expect(!InlineShellApproval.canFollowEditorEdits(path))
    #expect(throws: InlineShellApproval.Failure.ineligibleDurableApproval) { try fixture.enroll(path, durable: true) }
    #expect(try FileSystem.RevisionedFile.read(at: fixture.files.sidecar) == nil)
    try fixture.enroll(path, durable: false)
    #expect(InlineShellApproval.isApproved(path, at: fixture.location))
  }

  private typealias FixtureFiles = InlineShellApprovalTests.Fixture

  @MainActor private struct Fixture {
    let files: FixtureFiles
    let document: ConfigurationDocument
    let layout: KeyCodeSystem.Layout.ShortcutLookup
    let commandID: String
    var location: ConfigurationLocation { files.location }

    init() async throws {
      let files = try FixtureFiles()
      let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
      let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"p","modifiers":["fn"]}]}}"#
      let (_, imported) = try await files.previewLegacy(trigger: trigger)
      var file = try #require(imported.document.file)
      let address = FixtureFiles.address
      try file.editWorkflow(at: address) { $0.commands.removeAll() }
      try file.appendInlineShell(FixtureFiles.source, at: address)
      file.requiresActivationReview = false
      let row = try #require(file.workflow(at: address).commands.first)
      try #require(row.keyboardScriptDigest != nil)
      let document = try ConfigurationReader.parse(file.encoded())
      try document.source.write(to: files.location.url)
      self.files = files
      self.document = document
      self.layout = layout
      commandID = row.id
    }

    func review(
      in snapshot: ConfigurationDocument? = nil, keyboard: Bool = false,
    ) throws -> InlineShellApproval.Review {
      let snapshot = snapshot ?? document
      if keyboard {
        let context = try #require(InlineShellApproval.ReviewContext(document: snapshot, layout: layout))
        return try #require(InlineShellApproval.keyboardReview(
          at: location, workflow: FixtureFiles.address, commandID: commandID, context: context,
        ))
      }
      return try #require(files.review(snapshot, commandID))
    }

    func storeURL(keyboard: Bool) -> URL {
      keyboard ? InlineShellApproval.keyboardApprovalURL(at: location) : files.sidecar
    }

    func enroll(_ review: InlineShellApproval.Review, durable: Bool) throws {
      try InlineShellApproval.setApproval(
        true, for: review, at: location,
        expectedStoreRevision: FileSystem.RevisionedFile.read(at: storeURL(keyboard: review.binding != nil)),
        followsEditorEdits: durable,
      )
    }

    func armed(in snapshot: ConfigurationDocument) throws -> [String: InlineShellApproval.Review] {
      let context = try #require(InlineShellApproval.ReviewContext(document: snapshot, layout: layout))
      let bytes = try Data(contentsOf: storeURL(keyboard: true))
      return try InlineShellApproval.completeFamilies(in: InlineShellApproval.keyboardGrants(
        InlineShellApproval.grants(from: bytes), at: location, bytes: bytes, context: context,
      ))
    }

    func verifyReceipt(_ review: InlineShellApproval.Review, follows: Bool) throws {
      let bytes = try Data(contentsOf: storeURL(keyboard: review.binding != nil))
      let store = try JSONDecoder().decode(InlineShellApproval.Store.self, from: bytes)
      let receipt = try #require(store.entries.first)
      #expect(store.revision != nil && store.entries.count == 1)
      #expect((receipt.durableID != nil) == follows)
      #expect(receipt.nonce == review.grant.nonce && receipt.sourceDigest == review.grant.sourceDigest)
      #expect(receipt.documentDigest == (follows ? Data(SHA256.hash(data: document.source)) : nil))
      #expect(InlineShellApproval.followsEditorEdits(review, at: location) == follows)
    }
  }
}
