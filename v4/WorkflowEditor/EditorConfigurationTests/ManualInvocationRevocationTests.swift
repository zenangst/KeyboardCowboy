import Commands
@testable import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@MainActor
struct ManualInvocationRevocationTests {
  @Test func `revoke restores trigger-only execution and keeps peer decisions and script stores`() async throws {
    let authorized = try await grantedRevision()
    let before = try #require(authorized.file)
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try write(authorized, in: home)
    let stores = [
      InlineShellApproval.manualApprovalURL(at: location), InlineShellApproval.keyboardApprovalURL(at: location),
    ]
    let sentinel = Data("synthetic untouched store".utf8)
    for store in stores { try sentinel.write(to: store) }

    let editor = EditorConfiguration()
    let observer = Task { await editor.watchConfiguration(at: location) }
    defer { observer.cancel() }
    try await selectTarget(in: editor, revision: authorized)
    let draft = try #require(editor.manualInvocationRevocationDraft())
    #expect(editor.manualInvocationDraft() == nil)
    try checkRoutes(in: before, manual: true)

    try await editor.revokeManualInvocation(draft)

    let saved = try ConfigurationReader.load(from: location.url)
    let after = try #require(saved.file)
    #expect(editor.document?.source == saved.source)
    #expect(editor.manualInvocationRevocationDraft() == nil)
    #expect(editor.manualInvocationDraft() != nil)
    try checkRoutes(in: after, manual: false)
    try checkOnlyTargetChanged(from: before, to: after)
    for store in stores { #expect(try Data(contentsOf: store) == sentinel) }
    #expect(editor.saveApprovalNotice != nil)
    try await checkRestoredContent(in: saved)
  }

  @Test func `a stale revocation cannot change selection or overwrite a newer disk revision`() async throws {
    let authorized = try await grantedRevision()
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try write(authorized, in: home)
    let editor = EditorConfiguration()
    let observer = Task { await editor.watchConfiguration(at: location) }
    defer { observer.cancel() }
    try await selectTarget(in: editor, revision: authorized)
    let draft = try #require(editor.manualInvocationRevocationDraft())

    editor.selectWorkflows(["peer"])
    await #expect(throws: ConfigurationWriter.SaveError.conflict) { try await editor.revokeManualInvocation(draft) }
    #expect(try Data(contentsOf: location.url) == authorized.source)

    editor.selectWorkflows(["target"])
    let revoke = try await ConfigurationWriter.prepareManualInvocationRevocation(
      in: authorized, workflow: address("target"),
    )
    let newer = authorized.source + Data([10])
    try newer.write(to: location.url, options: .atomic)
    #expect(throws: ConfigurationWriter.SaveError.conflict) { try ConfigurationWriter.save(revoke, at: location) }
    await #expect(throws: ConfigurationWriter.SaveError.conflict) { try await editor.revokeManualInvocation(draft) }
    #expect(try Data(contentsOf: location.url) == newer)
  }

  @Test(arguments: [false, true])
  func `revocation carries only currently valid native durable approvals`(invalidKeyboard: Bool) async throws {
    let (document, commands) = try await revisionWithScripts()
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try write(document, in: home)
    let receipts = try installFixtureReceipts(in: document, at: location, commands: commands)
    let keyboardStore = InlineShellApproval.keyboardApprovalURL(at: location)
    let invalidStore = Data("invalid synthetic keyboard store".utf8)
    if invalidKeyboard { try invalidStore.write(to: keyboardStore) }
    let editor = EditorConfiguration()
    let observer = Task { await editor.watchConfiguration(at: location) }
    defer { observer.cancel() }
    try await selectTarget(in: editor, revision: document)

    try await editor.revokeManualInvocation(#require(editor.manualInvocationRevocationDraft()))

    let saved = try #require(editor.document)
    try checkRoutes(in: #require(saved.file), manual: false)
    #expect((editor.saveApprovalNotice != nil) == invalidKeyboard)
    if invalidKeyboard { #expect(try Data(contentsOf: keyboardStore) == invalidStore) }
    try checkFixtureReceipts(in: saved, at: location, commands: commands, previous: receipts)
  }

  @Test func `unavailable keyboard layout preserves only the usable manual store`() async throws {
    let (document, commands) = try await revisionWithScripts()
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try write(document, in: home)
    let receipts = try installFixtureReceipts(in: document, at: location, commands: commands)
    let keyboardStore = InlineShellApproval.keyboardApprovalURL(at: location)
    // A schema-2 entry requires a layout lookup before any keyboard receipt can be checked.
    let keyboardBytes = try JSONEncoder().encode(InlineShellApproval.Store(entries: receipts, revision: UUID()))
    try keyboardBytes.write(to: keyboardStore)
    let trust = try InlineShellApproval.editorTrust(in: document, at: location, forManualRevocation: true) {
      throw CocoaError(.featureUnsupported)
    }
    let edit = try await ConfigurationWriter.prepareManualInvocationRevocation(
      in: document, workflow: address("target"),
    )
    let guarded = try await ConfigurationWriter.prepareEditorEdit(edit, in: document, at: location, trust: trust)

    #expect(try !ConfigurationWriter.saveEditorEdit(guarded, at: location))

    let saved = try ConfigurationReader.load(from: location.url)
    try checkRoutes(in: #require(saved.file), manual: false)
    try checkFixtureReceipts(in: saved, at: location, commands: commands, previous: receipts)
    #expect(try Data(contentsOf: keyboardStore) == keyboardBytes)
  }

  @Test func `revocation cannot revive a receipt from before the grant`() async throws {
    let (granted, commands) = try await revisionWithScripts()
    var file = try #require(granted.file)
    try file.editWorkflow(at: address("target")) { $0.manualInvocationReviewDigest = nil }
    let prior = try ConfigurationReader.parse(file.encoded())
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try write(prior, in: home)
    _ = try installFixtureReceipts(in: prior, at: location, commands: commands)
    try granted.source.write(to: location.url, options: .atomic)
    let stale = try scriptReview("valid", in: granted, at: location, commands: commands)
    try #require(!InlineShellApproval.isApproved(stale, at: location))

    let edit = try await ConfigurationWriter.prepareManualInvocationRevocation(
      in: granted, workflow: address("target"),
    )
    try ConfigurationWriter.save(edit, at: location)

    let saved = try ConfigurationReader.load(from: location.url)
    #expect(saved.source != prior.source)
    let review = try scriptReview("valid", in: saved, at: location, commands: commands)
    #expect(!InlineShellApproval.isApproved(review, at: location))
  }
}

private extension ManualInvocationRevocationTests {
  func checkFixtureReceipts(
    in saved: ConfigurationDocument, at location: ConfigurationLocation, commands: [String: String],
    previous receipts: [InlineShellApproval.Grant],
  ) throws {
    let valid = try scriptReview("valid", in: saved, at: location, commands: commands)
    #expect(InlineShellApproval.isApproved(valid, at: location))
    let store = InlineShellApproval.manualApprovalURL(at: location)
    let stored = try InlineShellApproval.grants(from: Data(contentsOf: store))
    #expect(stored.first { $0.key == valid.grant.key }?.durableID == receipts.first?.durableID)
    #expect(stored.filter { $0.key != valid.grant.key } == Array(receipts.dropFirst()))
    for id in ["stale-script", "untagged", "wrong-schema", "removed"] {
      let review = try scriptReview(id, in: saved, at: location, commands: commands)
      #expect(!InlineShellApproval.isApproved(review, at: location))
    }
  }

  func revisionWithScripts() async throws -> (ConfigurationDocument, [String: String]) {
    var file = try #require(try await grantedRevision().file)
    var commands: [String: String] = [:]
    for id in ["valid", "stale-script", "untagged", "wrong-schema", "removed"] {
      let row = ConfigurationDocument.Workflow(id: id, name: id, isEnabled: true, commands: [])
      file.configurations[0].groups[0].workflows.append(row)
      try file.appendInlineShell(":", at: address(id))
      commands[id] = try file.workflow(at: address(id)).commands.first?.id
    }
    file.requiresActivationReview = false
    let snapshot = try ConfigurationReader.parse(file.encoded())
    let granted = try await ConfigurationWriter.prepareManualInvocationOptIn(in: snapshot, workflow: address("target"))
    return (granted.document, commands)
  }

  func installFixtureReceipts(
    in document: ConfigurationDocument, at location: ConfigurationLocation, commands: [String: String],
  ) throws -> [InlineShellApproval.Grant] {
    let valid = try scriptReview("valid", in: document, at: location, commands: commands)
    try #require(InlineShellApproval.canFollowEditorEdits(valid))
    let receipt = try InlineShellApproval.durableGrant(for: valid, id: UUID())
    let entries = try [receipt] + ["stale-script", "untagged", "wrong-schema"].map { id in
      let review = try scriptReview(id, in: document, at: location, commands: commands)
      var entry = try InlineShellApproval.durableGrant(for: review, id: UUID())
      switch id {
      case "stale-script": entry.documentDigest = Data([1])
      case "untagged": entry.policy = review.grant.policy
      default: entry.policy = "follows-editor-edits/v1/" + review.grant.policy
      }
      return entry
    }
    let store = InlineShellApproval.Store(entries: entries, revision: UUID())
    try JSONEncoder().encode(store).write(to: InlineShellApproval.manualApprovalURL(at: location))
    try #require(InlineShellApproval.isApproved(valid, at: location))
    return entries
  }

  func scriptReview(
    _ id: String, in document: ConfigurationDocument, at location: ConfigurationLocation,
    commands: [String: String],
  ) throws -> InlineShellApproval.Review {
    let command = try #require(commands[id])
    return try #require(InlineShellApproval.review(
      in: document, at: location, workflow: address(id), commandID: command,
    ))
  }

  func grantedRevision() async throws -> ConfigurationDocument {
    let step = ConfigurationDocument.CommandRow(
      id: "step", name: "Synthetic step", isEnabled: true, kind: "systemCommand",
      content: .openNotification(.init(id: "step")),
    )
    let target = ConfigurationDocument.Workflow(
      id: "target", name: "Target", isEnabled: true, commands: [step], requiresTriggerForRun: true,
      keyboardActivation: .init(keyCode: 12, modifiers: [.control], bundleIdentifier: "example.scoped"),
    )
    let peers = ["peer", "denied", "stale"].map { id in
      ConfigurationDocument.Workflow(id: id, name: id, isEnabled: true, commands: [step], requiresTriggerForRun: true)
    }
    let call = Command.WorkflowCall(workflowID: target.id, meta: .init(id: "call"))
    let caller = ConfigurationDocument.Workflow(id: "caller", name: "Caller", isEnabled: true, commands: [
      .init(id: "call", name: "Call", isEnabled: true, kind: "runWorkflow", content: .runWorkflow(call)),
    ])
    let group = ConfigurationDocument.Group(
      id: "group", name: "Group", symbol: "", color: "", isEnabled: true, workflows: [target, caller] + peers,
    )
    var file = ConfigurationFile(
      configurations: [.init(id: "config", name: "Config", groups: [group])], requiresActivationReview: false,
    )
    file.schemaVersion = ConfigurationFile.nativeVersion
    let initial = try ConfigurationReader.parse(file.encoded())
    try checkRoutes(in: file, manual: false)
    let first = try await ConfigurationWriter.prepareManualInvocationOptIn(in: initial, workflow: address("target"))
    let both = try await ConfigurationWriter.prepareManualInvocationOptIn(in: first.document, workflow: address("peer"))
    var withStalePeer = try #require(both.document.file)
    try withStalePeer.editWorkflow(at: address("stale")) { $0.manualInvocationReviewDigest = Data([1]) }
    return try ConfigurationReader.parse(withStalePeer.encoded())
  }

  func checkRoutes(in file: ConfigurationFile, manual: Bool) throws {
    let chord = try #require(file.keyboardActivations().first { $0.workflowID == "target" }?.chord)
    #expect(chord.bundleIdentifier == "example.scoped")
    #expect(try file.workflowForRun("target", throughTrigger: true).id == "target")
    if manual {
      #expect(try file.workflowForRun("target").id == "target")
    } else {
      #expect(throws: ConfigurationFile.RunBlocker.unsupported) { try file.workflowForRun("target") }
    }
    #expect(try file.executionSupport(for: file.workflowForRun("caller")).isRunnable == manual)
  }

  func checkOnlyTargetChanged(from before: ConfigurationFile, to after: ConfigurationFile) throws {
    var expected = before
    try expected.editWorkflow(at: address("target")) { $0.manualInvocationReviewDigest = nil }
    #expect(expected.inlineShellPublication != after.inlineShellPublication)
    expected.inlineShellPublication = after.inlineShellPublication
    #expect(try expected.encoded() == after.encoded())
    #expect(try after.workflowForRun("peer").id == "peer")
    for id in ["denied", "stale"] {
      #expect(throws: ConfigurationFile.RunBlocker.unsupported) { try after.workflowForRun(id) }
      #expect(!after.canRevokeManualInvocation(at: address(id)))
    }
    #expect(!after.canRevokeManualInvocation(at: address("caller")))
  }

  func checkRestoredContent(in revoked: ConfigurationDocument) async throws {
    let target = address("target")
    let edited = try await ConfigurationWriter.prepareEdit(in: revoked) { file in
      try file.editWorkflow(at: target) { $0.name = "Edited" }
    }
    let restored = try await ConfigurationWriter.prepareEdit(in: edited.document) { file in
      try file.editWorkflow(at: target) { $0.name = "Target" }
    }
    try checkRoutes(in: #require(restored.document.file), manual: false)
  }

  func selectTarget(in editor: EditorConfiguration, revision: ConfigurationDocument) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while editor.document?.source != revision.source, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(editor.document?.source == revision.source)
    editor.selectWorkflows(["target"])
  }

  func write(_ document: ConfigurationDocument, in home: URL) throws -> ConfigurationLocation {
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    try document.source.write(to: location.url)
    return location
  }

  func address(_ id: String) -> ConfigurationWriter.WorkflowAddress {
    .init(configurationID: "config", groupID: "group", workflowID: id)
  }
}
