import Configuration
import Foundation
import KeyCodeSystem
import ServiceIPC
import Testing
@testable import WorkflowEditor

@MainActor
struct NativeImportTests {
  private let bytes = Data(#"""
  [{"id":"config","name":"Fixture","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"reserved","name":"Retired","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"p"}]}},
     "commands":[{"bundledCommand":{"kind":{"workspace":{"command":{"appToggleModifiers":["r@"]}}},
       "meta":{"id":"old","name":"Old","enabled":true}}}]},
    {"id":"peer","name":"Native","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"j","modifiers":["@"]}]}},
     "commands":[{"windowTilingCommand":{"kind":"fill","meta":{"id":"step","name":"Fill","enabled":true}}}]}
  ]}]}]

  """#.utf8)

  @Test func `Editor first import rejects stale review then saves a pending native file and recovery`() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let source = home.appending(path: "v3.json")
    try bytes.write(to: source)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: source)
    let editor = EditorConfiguration()
    let observer = Task { await editor.watchConfiguration(at: location) }
    defer { observer.cancel() }
    let deadline = ContinuousClock.now + .seconds(3)
    while editor.location == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(editor.location?.url == location.url)
    try await checkReaderFailures(editor, draft: draft, at: location, home: home)
    let digest = location.snapshotDigest(for: Data())
    let reader = ServiceIPC.Status(serviceVersion: "4.0.61", configuration: .missing, hasSnapshot: false,
                                   triggerOnlyImportLocationDigest: digest)
    let endpoint = ServiceIPC.Endpoint(directory: home.appending(path: "ipc"))
    let server = try ServiceIPC.Server(at: endpoint, status: { reader })
    defer { server.stop() }
    try (bytes + Data([32])).write(to: source)
    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await editor.importLegacy(draft) { Issue.record("Source drift must stop before probing"); return reader }
    }
    #expect(!FileManager.default.fileExists(atPath: location.url.path))
    try bytes.write(to: source)
    let recovery = try await editor.importLegacy(draft) {
      try EditorConfiguration.triggerOnlyImportStatus(at: endpoint)
    }
    let saved = try ConfigurationReader.load(from: location.url)
    #expect(editor.document?.source == saved.source)
    #expect(editor.canReviewActivation)
    try check(saved)
    #expect(saved.file?.configurations[0].groups[0].workflows.first?.requiresTriggerForRun == true)
    await #expect(throws: ConfigurationWriter.SaveError.importDestinationExists) {
      try await editor.importLegacy(draft) { reader }
    }
    try await restore(recovery, in: home, expected: bytes)
    #expect(try Data(contentsOf: source) == bytes)
    #expect(try Data(contentsOf: location.url) == saved.source)
    try await checkManualReview(editor, at: location)
  }

  @Test func `existing v4 exports only the reviewed revision and never imports over it`() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let source = home.appending(path: "v3.json")
    try bytes.write(to: source)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: source)
    let edit = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      $0.configurations[0].groups[0].workflows[1].name = "Daily edit"
    }
    try edit.document.source.write(to: location.url)
    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await ConfigurationWriter.exportNative(draft.document, at: location)
    }
    await #expect(throws: ConfigurationWriter.SaveError.importDestinationExists) {
      try await ConfigurationWriter.importNative(draft, at: location) { _ in
        Issue.record("An existing destination should not require a reader probe")
      }
    }
    let review = try await ConfigurationWriter.prepareNativeMigrationReview(edit.document, at: location)
    let recovery = try await ConfigurationWriter.exportNative(edit.document, at: location)
    let saved = try ConfigurationReader.load(from: recovery.appending(path: "workflows.json"))
    #expect(review.permissions.pendingSource == saved.source)
    try check(saved)
    #expect(saved.file?.configurations[0].groups[0].workflows.first?.requiresTriggerForRun == nil)
    #expect(saved.configurations[0].groups[0].workflows.first?.name == "Daily edit")
    try await restore(recovery, in: home, expected: edit.document.source)
    #expect(try Data(contentsOf: location.url) == edit.document.source)
  }

  @Test func `migration preview uses the prepared upgrade counts without exporting or granting`() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let source = home.appending(path: "v3.json")
    try bytes.write(to: source)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: source)
    let saved = draft.document.source
    try saved.write(to: location.url)
    let request = MigrationReviewRequest(snapshot: draft.document, location: location)

    let presentation = try await request.prepare().presentation

    #expect(presentation.preservedWorkflows == 1)
    #expect(presentation.withheldWorkflows == 1)
    #expect(presentation.keyboard.isEmpty && presentation.manual.isEmpty)
    #expect(try Data(contentsOf: location.url) == saved)
    let contents = try FileManager.default.contentsOfDirectory(atPath: location.url.deletingLastPathComponent().path)
    #expect(contents == [location.url.lastPathComponent])

    let changed = saved + Data("\n".utf8)
    try changed.write(to: location.url, options: .atomic)
    await #expect(throws: MigrationPermissionPreview.Failure.conflict) {
      try await request.prepare()
    }
    #expect(try Data(contentsOf: location.url) == changed)
  }

  private func checkReaderFailures(
    _ editor: EditorConfiguration, draft: ConfigurationWriter.LegacyImport, at location: ConfigurationLocation,
    home: URL,
  ) async throws {
    let endpoint = ServiceIPC.Endpoint(directory: home.appending(path: "old"))
    let old = ServiceIPC.Status(serviceVersion: "4.0.61", configuration: .missing, hasSnapshot: false)
    let server = try ServiceIPC.Server(at: endpoint, status: { old })
    defer { server.stop() }
    await #expect(throws: ConfigurationWriter.SaveError.importReaderUnavailable) {
      try await editor.importLegacy(draft) { try EditorConfiguration.triggerOnlyImportStatus(at: endpoint) }
    }
    let other = ServiceIPC.Status(serviceVersion: "4.0.61", configuration: .missing, hasSnapshot: false,
                                  triggerOnlyImportLocationDigest: Data(repeating: 0, count: 32))
    let loaded = ServiceIPC.Status(serviceVersion: "4.0.61", configuration: .loaded, hasSnapshot: true,
                                   triggerOnlyImportLocationDigest: location.snapshotDigest(for: Data()))
    for status in [nil, other, loaded] {
      await #expect(throws: ConfigurationWriter.SaveError.importReaderUnavailable) {
        try await editor.importLegacy(draft) { status }
      }
    }
    await #expect(throws: ConfigurationWriter.SaveError.importReaderUnavailable) {
      try await editor.importLegacy(draft) { throw ServiceIPC.Failure.protocolMismatch }
    }
    let parent = location.url.deletingLastPathComponent()
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
  }

  private func checkManualReview(_ editor: EditorConfiguration, at location: ConfigurationLocation) async throws {
    editor.selectWorkflows(["peer"])
    #expect(editor.manualInvocationDraft() == nil)
    let activation = try #require(editor.activationDraft())
    try await editor.approveActivation(activation)
    let reviewed = try #require(editor.manualInvocationDraft())
    #expect(throws: ConfigurationFile.RunBlocker.unsupported) {
      try #require(editor.document?.file).workflowForRun("peer")
    }
    try await editor.approveManualInvocation(reviewed)
    #expect(try ConfigurationReader.load(from: location.url).file?.workflowForRun("peer").id == "peer")
    #expect(editor.manualInvocationDraft() == nil)
    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await editor.approveManualInvocation(reviewed)
    }
  }

  private func check(_ saved: ConfigurationDocument) throws {
    let file = try #require(saved.file)
    #expect(file.schemaVersion == 2 && file.requiresActivationReview)
    #expect(file.configurations[0].groups[0].workflows.map(\.id) == ["peer"])
    #expect(saved.source.range(of: Data("legacyPayload".utf8)) == nil)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let reserved = file.previewMacroSlot(
      key: "p", modifiers: [.rightCommand], bundleIdentifier: "test.app", layout: layout,
    )
    #expect(reserved?.claims.contains { $0.workflowID == "reserved" && $0.kind == .workspace } == true)
    let peer = file.previewMacroSlot(key: "j", modifiers: [.leftCommand], bundleIdentifier: "test.app", layout: layout)
    #expect(peer?.claims.map(\.workflowID) == ["peer"])
  }

  private func restore(_ recovery: URL, in home: URL, expected: Data) async throws {
    let restored = home.appending(path: "restored")
    try await ConfigurationWriter.restoreNativeSource(from: recovery, to: restored)
    #expect(try Data(contentsOf: restored) == expected)
    try Data().write(to: recovery.appendingPathExtension("receipt"))
    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await ConfigurationWriter.restoreNativeSource(from: recovery, to: home.appending(path: "invalid"))
    }
  }
}
