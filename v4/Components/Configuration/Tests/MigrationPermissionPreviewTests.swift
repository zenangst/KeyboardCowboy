import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@MainActor
struct MigrationPermissionPreviewTests {
  @Test(arguments: [false, true])
  func `former permissions are separate and proposals do not become grants`(direct: Bool) async throws {
    let fixture = try await Fixture(direct: direct)
    let preview = try await fixture.preview()
    let keyboard = try #require(preview.rows.first { $0.id.kind == .keyboard })
    let manual = try #require(preview.rows.first { $0.id.kind == .manual })
    #expect(preview.rows.count == 2)
    #expect(preview.rows.allSatisfy { row in
      row.id.location == fixture.location.url.standardizedFileURL && row.id.workflow == Fixture.address() &&
        row.id.commandID == "first" && row.classification == .equivalent &&
        row.original.nonce == row.projected?.nonce
    })
    #expect(keyboard.pending == nil && keyboard.projected?.binding == keyboard.original.binding)
    #expect(keyboard.original.fingerprint != keyboard.projected?.fingerprint)
    #expect((keyboard.original.sourceDigest != keyboard.projected?.sourceDigest) == direct)
    #expect(manual.pending?.binding == nil && manual.pending?.source == manual.original.source)
    #expect(manual.pending?.source == manual.projected?.source)
    #expect(manual.projected?.policy == "native/" + manual.original.policy)
    #expect((manual.original.sourceDigest != manual.projected?.sourceDigest) == direct)
    #expect(preview.pendingSource == fixture.pending.source)
    #expect(try ConfigurationReader.parse(preview.projectedSource).file?.requiresActivationReview == false)
    try await fixture.validate(preview)
    #expect(try Data(contentsOf: fixture.location.url) == fixture.original.source)
    #expect(try Data(contentsOf: fixture.keyboardURL) == fixture.keyboardBytes)
    #expect(try Data(contentsOf: fixture.files.sidecar) == fixture.manualBytes)
    let projected = try ConfigurationReader.parse(preview.projectedSource)
    let candidate = try #require(fixture.files.review(projected))
    #expect(!InlineShellApproval.isApproved(candidate, at: fixture.location))
    #expect(InlineShellApproval.approvedKeyboardReviews(in: projected, at: fixture.location).isEmpty)
  }

  @Test func `classify narrowed scope and changed nonce without substituting a manual review`() async throws {
    let fixture = try await Fixture()
    var file = try #require(fixture.pending.file)
    file.configurations[0].groups[0].applicationRule = .allow(["org.example.Scope"])
    let row = try file.workflow(at: Fixture.address()).commands[0]
    var changed = row
    changed.inlineShellRevision = UUID()
    try file.editWorkflow(at: Fixture.address()) { $0.commands[0] = changed }
    let preview = try await fixture.preview(try ConfigurationReader.parse(file.encoded()))
    let keyboard = try #require(preview.rows.first { $0.id.kind == .keyboard })
    let manual = try #require(preview.rows.first { $0.id.kind == .manual })
    #expect(keyboard.classification == .changed)
    #expect(keyboard.original.binding?.allowedBundles == [])
    #expect(keyboard.projected?.binding?.allowedBundles == ["org.example.Scope"])
    #expect(manual.classification == .changed)
    #expect(manual.original.source == manual.projected?.source && manual.original.nonce != manual.projected?.nonce)

    try file.editWorkflow(at: Fixture.address()) {
      $0.keyboardBinding = nil
      $0.trigger = nil
    }
    let missing = try await fixture.preview(try ConfigurationReader.parse(file.encoded()))
    #expect(missing.rows.first { $0.id.kind == .keyboard }?.classification == .unavailable(.noProjectedReview))
    #expect(missing.rows.first { $0.id.kind == .manual }?.projected != nil)
  }

  @Test func `duplicate workflow addresses and manual deny fail closed`() async throws {
    let fixture = try await Fixture()
    var file = try #require(fixture.pending.file)
    try file.editWorkflow(at: Fixture.address()) { $0.preventsManualExecution = true }
    let denied = try await fixture.preview(try ConfigurationReader.parse(file.encoded()))
    let manual = try #require(denied.rows.first { $0.id.kind == .manual })
    #expect(manual.pending == nil && manual.projected == nil)
    #expect(manual.classification == .unavailable(.noProjectedReview))

    file.configurations[0].groups[0].workflows.append(try file.workflow(at: Fixture.address()))
    #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(file.encoded()) }
  }

  @Test func `archive to native scope preserves identity but a replacement scope does not`() async throws {
    let fixture = try await Fixture(scoped: true)
    let preview = try await fixture.preview()
    let keyboard = try #require(preview.rows.first { $0.id.kind == .keyboard })
    #expect(keyboard.original.keyboardScopeID == "scope" && keyboard.projected?.keyboardScopeID == "scope")
    #expect(keyboard.classification == .equivalent)

    var file = try #require(fixture.pending.file)
    file.configurations[0].groups[0].applicationScope = .init(.allow(["org.example.Scope"]), id: "replacement")
    let changed = try await fixture.preview(try ConfigurationReader.parse(file.encoded()))
    let changedKeyboard = try #require(changed.rows.first { $0.id.kind == .keyboard })
    #expect(changedKeyboard.original.binding == changedKeyboard.projected?.binding)
    #expect(changedKeyboard.classification == .changed)
    #expect(changed.rows.first { $0.id.kind == .manual }?.classification == .equivalent)
  }

  @Test func `one store cannot add the other permission kind`() async throws {
    let fixture = try await Fixture()
    try FileManager.default.removeItem(at: fixture.files.sidecar)
    #expect(try await fixture.preview().rows.map(\.id.kind) == [.keyboard])
    try fixture.manualBytes.write(to: fixture.files.sidecar)
    try FileManager.default.removeItem(at: fixture.keyboardURL)
    #expect(try await fixture.preview().rows.map(\.id.kind) == [.manual])
  }

  @Test func `writer returns counts and permissions without exporting a publication`() async throws {
    let fixture = try await Fixture()
    let parent = fixture.location.url.deletingLastPathComponent()
    let existing = try Set(FileManager.default.contentsOfDirectory(atPath: parent.path))
    let review = try await ConfigurationWriter.prepareNativeMigrationReview(fixture.original, at: fixture.location)
    #expect(review.preservedWorkflowCount == 3 && review.withheldWorkflowCount == 0)
    #expect(review.permissions.rows.filter { $0.id.kind == .manual }.map(\.classification) == [.equivalent])
    #expect(try Set(FileManager.default.contentsOfDirectory(atPath: parent.path)) == existing)
    #expect(try Data(contentsOf: fixture.location.url) == fixture.original.source)
  }

  @Test func `compiled file drift invalidates a preview without changing its receipt`() async throws {
    let files = try InlineShellApprovalTests.Fixture()
    let home = try #require(realpath(files.home.path, nil))
    defer { free(home) }
    let url = URL(filePath: String(cString: home)).appending(path: "fixture.scpt")
    let bytes = Data("FasdUAS inert".utf8)
    try bytes.write(to: url)
    let script = Command.Script(
      kind: .appleScript(variant: .regular), source: .path(url.path), meta: .init(id: "first", name: "File"),
    )
    let payload = try #require(String(bytes: JSONEncoder().encode(["scriptCommand": script]), encoding: .utf8))
    let (_, imported) = try await files.previewLegacy(payload)
    var file = try #require(imported.document.file)
    file.requiresActivationReview = false
    let original = try ConfigurationReader.parse(file.encoded())
    try original.source.write(to: files.location.url)
    let review = try #require(files.review(original))
    try InlineShellApproval.approve(review, at: files.location)
    let stored = try Data(contentsOf: files.sidecar)
    let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    let publication = try await ConfigurationWriter.NativePublication(upgrading: files.location.url, layout: layout)
    let pending = publication.document
    let preview = try await MigrationPermissionPreview.prepare(
      original: original, pending: pending, at: files.location, layout: layout,
    )
    let row = try #require(preview.rows.first)
    #expect(row.classification == .equivalent && row.projected?.compiledAppleScript?.bytes == bytes)
    try Data("FasdUAS changed".utf8).write(to: url)
    await #expect(throws: MigrationPermissionPreview.Failure.conflict) {
      try await preview.validate(pending: pending, at: files.location, layout: layout)
    }
    #expect(try Data(contentsOf: files.sidecar) == stored)
  }

  @Test func `layout location candidate and either sidecar must still match`() async throws {
    let fixture = try await Fixture()
    let preview = try await fixture.preview()
    let otherLayout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.Dvorak").legacyShortcutLookup()
    await #expect(throws: MigrationPermissionPreview.Failure.conflict) {
      try await preview.validate(pending: fixture.pending, at: fixture.location, layout: otherLayout)
    }
    let other = try InlineShellApprovalTests.Fixture()
    try fixture.original.source.write(to: other.location.url)
    try fixture.manualBytes.write(to: other.sidecar)
    try fixture.keyboardBytes.write(to: InlineShellApproval.keyboardApprovalURL(at: other.location))
    await #expect(throws: MigrationPermissionPreview.Failure.conflict) {
      try await preview.validate(pending: fixture.pending, at: other.location, layout: fixture.layout)
    }
    #expect(try await MigrationPermissionPreview.prepare(
      original: fixture.original, pending: fixture.pending, at: other.location, layout: fixture.layout,
    )
    .rows
    .isEmpty)

    let changed = try ConfigurationReader.parse(fixture.pending.source + Data("\n".utf8))
    await #expect(throws: MigrationPermissionPreview.Failure.conflict) {
      try await fixture.validate(preview, pending: changed)
    }
    for (url, bytes) in [(fixture.files.sidecar, fixture.manualBytes), (fixture.keyboardURL, fixture.keyboardBytes)] {
      try FileManager.default.removeItem(at: url)
      await #expect(throws: MigrationPermissionPreview.Failure.conflict) { try await fixture.validate(preview) }
      await #expect(throws: MigrationPermissionPreview.Failure.conflict) {
        try await preview.validateRevisions(at: fixture.location, layout: fixture.layout)
      }
      try bytes.write(to: url)
    }
    try (fixture.original.source + Data("\n".utf8)).write(to: fixture.location.url)
    await #expect(throws: MigrationPermissionPreview.Failure.conflict) { try await fixture.validate(preview) }
  }

  @Test func `malformed and duplicate receipts are rejected`() async throws {
    let fixture = try await Fixture()
    try Data(#"{"entries":null}"#.utf8).write(to: fixture.files.sidecar)
    await #expect(throws: InlineShellApproval.Failure.invalidStore) { _ = try await fixture.preview() }
    try fixture.manualBytes.write(to: fixture.files.sidecar)

    let entry = try #require(try InlineShellApproval.grants(from: fixture.keyboardBytes).first)
    try Fixture.encode([entry, entry]).write(to: fixture.keyboardURL)
    await #expect(throws: InlineShellApproval.Failure.invalidStore) { _ = try await fixture.preview() }
  }
}

private extension MigrationPermissionPreviewTests {
  @MainActor struct Fixture {
    let files: InlineShellApprovalTests.Fixture
    let layout: KeyCodeSystem.Layout.ShortcutLookup
    let original: ConfigurationDocument
    let pending: ConfigurationDocument
    let manualBytes: Data
    let keyboardBytes: Data

    var location: ConfigurationLocation { files.location }
    var keyboardURL: URL { InlineShellApproval.keyboardApprovalURL(at: location) }

    init(direct: Bool = false, scoped: Bool = false) async throws {
      let files = try InlineShellApprovalTests.Fixture()
      let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
      let file = try Self.originalFile(direct: direct, scoped: scoped)
      try file.encoded().write(to: files.location.url)
      let original = try ConfigurationReader.load(from: files.location.url)
      let manual = try #require(files.review(original))
      try InlineShellApproval.approve(manual, at: files.location)
      let keyboard = try #require(InlineShellApproval.ReviewContext(document: original, layout: layout))
      let receipts = try ["workflow", "stale"].map { id in
        let grant = try #require(InlineShellApproval.keyboardReview(
          at: files.location, workflow: Self.address(id), commandID: "first", context: keyboard,
        )?.grant)
        guard id == "stale" else { return grant }

        return InlineShellApproval.Grant(
          key: grant.key, nonce: UUID(), sourceDigest: grant.sourceDigest, policy: grant.policy,
          fingerprint: grant.fingerprint, allowedBundles: grant.allowedBundles, excludedBundles: grant.excludedBundles,
        )
      }
      keyboardBytes = try Self.encode(receipts)
      try keyboardBytes.write(to: InlineShellApproval.keyboardApprovalURL(at: files.location))
      manualBytes = try Data(contentsOf: files.sidecar)
      self.files = files
      self.layout = layout
      self.original = original
      pending = try await ConfigurationWriter.NativePublication(upgrading: files.location.url, layout: layout).document
    }

    static func originalFile(direct: Bool, scoped: Bool) throws -> ConfigurationFile {
      let legacy = InlineShellApprovalTests.Fixture.legacyPayload
      let payload = LegacyJSON(direct
        ? legacy.replacingOccurrences(of: InlineShellApprovalTests.Fixture.source, with: "/usr/bin/printf fixture")
        : legacy)
      let script = try #require(ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload))
      let workflows = zip(["workflow", "stale", "ungranted"], ["a", "s", "d"]).map { id, key in
        let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"\#(key)","modifiers":["fn"]}]}}"#
        let row = ConfigurationDocument.CommandRow(
          id: "first", name: "Shell", isEnabled: true, kind: "scriptCommand", content: .script(script),
          legacyPayload: payload, inlineShellRevision: UUID(),
        )
        return ConfigurationDocument.Workflow(
          id: id, name: id, isEnabled: true, commands: [row], execution: "serial", trigger: LegacyJSON(trigger),
        )
      }
      var group = ConfigurationDocument.Group(
        id: "group", name: "Group", symbol: "", color: "", isEnabled: true, workflows: workflows,
      )
      if scoped { group.rule = LegacyJSON(#"{"id":"scope","allowedBundleIdentifiers":["org.example.Scope"]}"#) }
      let configuration = ConfigurationDocument.Configuration(id: "config", name: "Configuration", groups: [group])
      return ConfigurationFile(configurations: [configuration], requiresActivationReview: false)
    }

    static func address(_ id: String = "workflow") -> ConfigurationWriter.WorkflowAddress {
      .init(configurationID: "config", groupID: "group", workflowID: id)
    }

    static func encode(_ entries: [InlineShellApproval.Grant]) throws -> Data {
      struct Store: Encodable { let entries: [InlineShellApproval.Grant] }
      return try JSONEncoder().encode(Store(entries: entries))
    }

    func preview(_ candidate: ConfigurationDocument? = nil) async throws -> MigrationPermissionPreview {
      try await MigrationPermissionPreview.prepare(
        original: original, pending: candidate ?? pending, at: location, layout: layout,
      )
    }

    func validate(_ preview: MigrationPermissionPreview, pending candidate: ConfigurationDocument? = nil) async throws {
      try await preview.validate(pending: candidate ?? pending, at: location, layout: layout)
    }
  }
}
