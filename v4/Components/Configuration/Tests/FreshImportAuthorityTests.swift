import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

struct FreshImportAuthorityTests {
  private static let address = ConfigurationWriter.WorkflowAddress(
    configurationID: "config", groupID: "group", workflowID: "legacy",
  )

  @Test(arguments: [
    "",
    #","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"p"}]}}"#,
    #","trigger":{"snippet":{"id":"snippet","text":"abc"}}"#,
  ])
  func `fresh plans cannot run by workflow ID after global activation`(trigger: String) async throws {
    let document = try await imported(trigger: trigger)
    let pending = try #require(document.file)
    #expect(throws: ConfigurationFile.RunBlocker.pendingReview) { try pending.workflowForRun("legacy") }
    let active = try await ConfigurationWriter.prepareActivationApproval(in: document).document
    let file = try #require(active.file)
    #expect(throws: ConfigurationFile.RunBlocker.unsupported) { try file.workflowForRun("legacy") }
    let row = try file.workflowForRun("legacy", throughTrigger: true)
    #expect(file.executionSupport(for: row).isRunnable)
    #expect(file.activationReview().runnableWorkflows.isEmpty)
    #expect(file.activationReview().triggerOnlyWorkflows.map(\.id) == ["legacy"])
  }

  @Test func `ordinary edits cannot enable a nested or duplicate run`() async throws {
    let document = try await imported(disabled: true)
    let active = try await ConfigurationWriter.prepareActivationApproval(in: document).document
    let disabled = try #require(active.file)
    #expect(throws: ConfigurationFile.RunBlocker.disabled) { try disabled.workflowForRun("legacy") }
    let edit = try await ConfigurationWriter.prepareEdit(in: active) { file in
      try file.setWorkflowEnabled(true, at: Self.address)
      try file.editWorkflow(at: Self.address) { $0.name = "Edited" }
      try file.duplicateWorkflow(at: Self.address, withID: "copy")
    }
    var file = try #require(ConfigurationReader.parse(edit.document.source).file)
    for id in ["legacy", "copy"] {
      #expect(throws: ConfigurationFile.RunBlocker.unsupported) { try file.workflowForRun(id) }
      let call = Command.WorkflowCall(workflowID: id, meta: .init(id: "call"))
      let caller = ConfigurationDocument.Workflow(id: "caller", name: "Caller", isEnabled: true, commands: [
        .init(id: "call", name: "Call", isEnabled: true, kind: "runWorkflow", content: .runWorkflow(call)),
      ])
      file.configurations[0].groups[0].workflows.append(caller)
      #expect(try !file.executionSupport(for: file.workflowForRun("caller")).isRunnable)
      #expect(try !file.executionSupport(for: file.workflowForRun("caller", throughTrigger: true)).isRunnable)
      file.configurations[0].groups[0].workflows.removeLast()
    }
  }

  @Test func `manual authorization is explicit revision-bound and exclusive of effect receipts`() async throws {
    let pending = try await imported()
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try await ConfigurationWriter.prepareManualInvocationOptIn(in: pending, workflow: Self.address)
    }
    let active = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    try active.source.write(to: location.url)

    let authorized = try await ConfigurationWriter.prepareManualInvocationOptIn(in: active, workflow: Self.address)
    try ConfigurationWriter.save(authorized, at: location)
    let reloaded = try ConfigurationReader.load(from: location.url)
    #expect(try reloaded.file?.workflowForRun("legacy").id == "legacy")
    #expect(try FileManager.default.contentsOfDirectory(atPath: location.url.deletingLastPathComponent().path) ==
      ["workflows.json"])
    #expect(throws: ConfigurationWriter.SaveError.conflict) { try ConfigurationWriter.save(authorized, at: location) }

    let changed = try await ConfigurationWriter.prepareEdit(in: reloaded) {
      try $0.editWorkflow(at: Self.address) { $0.name = "Changed" }
    }
    let reverted = try await ConfigurationWriter.prepareEdit(in: changed.document) {
      try $0.editWorkflow(at: Self.address) { $0.name = "Open" }
    }
    for revision in [changed.document, reverted.document] {
      let file = try #require(revision.file)
      #expect(throws: ConfigurationFile.RunBlocker.unsupported) { try file.workflowForRun("legacy") }
      #expect(try file.workflow(at: Self.address).manualInvocationReviewDigest == nil)
    }
  }

  @Test func `reimport comparison ignores native invocation authority`() async throws {
    let native = try await imported()
    var incoming = try #require(native.file)
    try incoming.editWorkflow(at: Self.address) { $0.requiresTriggerForRun = nil }
    let compared = try ConfigurationReader.parse(incoming.encoded())
    #expect(ConfigurationWriter.migrationConflicts(native: native, incoming: compared).isEmpty)
  }

  private func imported(trigger: String = "", disabled: Bool = false) async throws -> ConfigurationDocument {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "v3.json")
    try Data(#"""
    [{"id":"config","name":"Fixture","groups":[{"id":"group","name":"Group","workflows":[{
      "id":"legacy","name":"Open","disabled":\#(disabled),
      "commands":[{"openCommand":{"path":"https://example.invalid/fixture",
      "meta":{"id":"open","name":"Open","enabled":true}}}]\#(trigger)
    }]}]}]
    """#.utf8).write(to: source)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: source)
    let layout = try await KeyCodeSystem.Layout.ShortcutLookup.current()
    return try ConfigurationWriter.NativePublication(importing: draft, layout: layout).document
  }
}
