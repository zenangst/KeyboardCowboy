@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

struct MigrationPublicationIntegrityTests {
  typealias Writer = ConfigurationWriter

  @MainActor @Test(arguments: [ConfigurationFile.currentVersion, ConfigurationFile.nativeVersion])
  func `only one concurrent save can replace an exact revision`(schemaVersion: Int) async throws {
    let fixture = try InlineShellApprovalTests.Fixture()
    let (_, imported) = try await fixture.previewLegacy()
    var file = try #require(imported.document.file)
    if schemaVersion == ConfigurationFile.nativeVersion {
      let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
      file = try #require(Writer.NativePublication(importing: imported, layout: layout).document.file)
    }
    let snapshot = try ConfigurationReader.parse(file.encoded())
    try snapshot.source.write(to: fixture.location.url)
    let address = InlineShellApprovalTests.Fixture.address
    let first = try await Writer.prepareEdit(in: snapshot) {
      try $0.editWorkflow(at: address) { $0.name = "First" }
    }
    let second = try await Writer.prepareEdit(in: snapshot) {
      try $0.editWorkflow(at: address) { $0.name = "Second" }
    }
    let location = fixture.location

    async let a = Self.attemptSave(first, at: location)
    async let b = Self.attemptSave(second, at: location)
    let (savedFirst, savedSecond) = try await (a, b)
    try #require(savedFirst != savedSecond)
    let saved = try ConfigurationReader.load(from: location.url)
    #expect(saved.source == (savedFirst ? first.document.source : second.document.source))
    #expect(saved.file?.schemaVersion == schemaVersion && saved.file?.requiresActivationReview == true)
  }

  @MainActor @Test
  func `a first-import collision retains its committed recovery and the destination winner`() async throws {
    let fixture = try InlineShellApprovalTests.Fixture()
    let (_, imported) = try await fixture.previewLegacy()
    let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    let plan = try Writer.NativePublication(importing: imported, layout: layout)
    let winner = imported.document.source
    try winner.write(to: fixture.location.url)

    #expect(throws: Writer.SaveError.importDestinationExists) {
      try plan.saveRecovery(at: fixture.location, importing: true)
    }
    #expect(try Data(contentsOf: fixture.location.url) == winner)
    #expect(try Data(contentsOf: imported.sourceURL) == imported.originalSource)
    let parent = fixture.location.url.deletingLastPathComponent()
    let entries = try FileManager.default.contentsOfDirectory(
      at: parent, includingPropertiesForKeys: nil,
    )
    let recovery = try #require(entries.first { $0.lastPathComponent.hasPrefix("Recovery-") && $0.hasDirectoryPath })
    #expect(Set(entries.map(\.lastPathComponent)) == [
      fixture.location.url.lastPathComponent, recovery.lastPathComponent,
      recovery.appendingPathExtension("receipt").lastPathComponent,
    ])
    #expect(try Data(contentsOf: recovery.appending(path: "workflows.json")) == plan.candidate)

    let restored = fixture.home.appending(path: "restored.json")
    try await Writer.restoreNativeSource(from: recovery, to: restored)
    #expect(try Data(contentsOf: restored) == imported.originalSource)
    try FileManager.default.removeItem(at: recovery.appending(path: "source.bin"))
    let missing = fixture.home.appending(path: "missing.json")
    await #expect(throws: Writer.SaveError.conflict) {
      try await Writer.restoreNativeSource(from: recovery, to: missing)
    }
    #expect(!FileManager.default.fileExists(atPath: missing.path))
    #expect(try Data(contentsOf: restored) == imported.originalSource)
    #expect(try Data(contentsOf: fixture.location.url) == winner)
  }

  @MainActor @Test(arguments: [false, true])
  func `export after one synthetic revocation does not publish either permission`(keyboard: Bool) async throws {
    let fixture = try InlineShellApprovalTests.Fixture()
    let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"a","modifiers":["fn"]}]}}"#
    let (_, imported) = try await fixture.previewLegacy(trigger: trigger)
    var file = try #require(imported.document.file)
    file.requiresActivationReview = false
    try file.encoded().write(to: fixture.location.url)
    let original = try ConfigurationReader.load(from: fixture.location.url)
    let manual = try #require(fixture.review(original))
    let bound = try #require(InlineShellApproval.keyboardReview(
      in: original, at: fixture.location, workflow: InlineShellApprovalTests.Fixture.address, commandID: "first",
    ))
    for review in [manual, bound] {
      try InlineShellApproval.approve(review, at: fixture.location)
    }
    let preview = try await Writer.prepareNativeMigrationReview(original, at: fixture.location).permissions
    try #require(preview.rows.count == 2)
    try InlineShellApproval.revoke(keyboard ? bound : manual, at: fixture.location)
    await #expect(throws: MigrationPermissionPreview.Failure.conflict) {
      try await preview.validateRevisions(at: fixture.location)
    }
    let stores = [fixture.sidecar, InlineShellApproval.keyboardApprovalURL(at: fixture.location)]
    let afterRevoke = try stores.map { try Data(contentsOf: $0) }
    let recovery = try await Writer.exportNative(original, at: fixture.location)
    let pending = try ConfigurationReader.load(from: recovery.appending(path: "workflows.json"))
    #expect(pending.source == preview.pendingSource && pending.file?.requiresActivationReview == true)
    #expect(try Data(contentsOf: fixture.location.url) == original.source)
    #expect(try stores.map { try Data(contentsOf: $0) } == afterRevoke)
    #expect(Set(try FileManager.default.contentsOfDirectory(atPath: recovery.path)) ==
      ["source.bin", "report.json", "workflows.json"])

    let pendingFile = try #require(pending.file)
    #expect(throws: ConfigurationFile.RunBlocker.pendingReview) {
      try pendingFile.workflowForRun(InlineShellApprovalTests.Fixture.address.workflowID)
    }
    try pending.source.write(to: fixture.location.url, options: .atomic)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: pending, at: fixture.location).isEmpty)
    let projected = try ConfigurationReader.parse(preview.projectedSource)
    try projected.source.write(to: fixture.location.url, options: .atomic)
    let projectedManual = try #require(fixture.review(projected))
    #expect(!InlineShellApproval.isApproved(projectedManual, at: fixture.location))
    #expect(InlineShellApproval.approvedKeyboardReviews(in: projected, at: fixture.location).isEmpty)
    #expect(try stores.map { try Data(contentsOf: $0) } == afterRevoke)
  }

  @concurrent private static func attemptSave(
    _ edit: Writer.Edit, at location: ConfigurationLocation,
  ) async throws -> Bool {
    do {
      try Writer.save(edit, at: location)
      return true
    } catch Writer.SaveError.conflict {
      return false
    }
  }
}
