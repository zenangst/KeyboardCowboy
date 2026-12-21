@testable import Configuration
import Foundation
import Testing

private let address = ConfigurationWriter.WorkflowAddress(
  configurationID: "config",
  groupID: "group",
  workflowID: "workflow",
)
private let originalCommand = ConfigurationDocument.CommandRow(
  id: "existing", name: "Existing", isEnabled: false, kind: "future", content: .unsupported,
  legacyPayload: LegacyJSON(#"{"future":[123456789012345678901234567890]}"#),
)

@Test(arguments: [false, true])
func `appending Dismiss Notification creates a manual step and follows activation review`(assigned: Bool) async throws {
  let original = try snapshot(assigned: assigned)
  let edit = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.appendDismissNotification(at: address)
  }

  let file = try #require(edit.document.file)
  let workflow = try file.workflow(at: address)
  try #require(workflow.commands.count == 2)
  #expect(workflow.commands.first?.id == originalCommand.id)
  #expect(workflow.commands.first?.legacyPayload?.source == originalCommand.legacyPayload?.source)
  let row = try #require(workflow.commands.last)
  guard case let .dismissNotification(metadata) = row.content else {
    Issue.record("Expected a typed Dismiss Notification command")
    return
  }

  #expect(UUID(uuidString: row.id) != nil && row.id == metadata.id)
  #expect(row.name == "Dismiss Notification" && row.name == metadata.name)
  #expect(row.kind == "systemCommand" && row.legacyPayload == nil)
  #expect(row.isEnabled == true && metadata.isEnabled)
  #expect(file.requiresActivationReview == assigned)
  #expect(workflow.keyboardActivation?.keyCode == (assigned ? 12 : nil))
  #expect(workflow.keyboardActivation?.modifiers == (assigned ? [.control] : nil))
  #expect(file.activationReview().runnableWorkflows.map(\.id) == [address.workflowID])
  guard case let .steps(steps) = file.executionSupport(for: workflow),
        steps.count == 1, case let .dismissNotification(step)? = steps.first
  else {
    Issue.record("Expected one runnable Dismiss Notification step")
    return
  }

  #expect(step == metadata)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: edit.document)
  let approvedFile = try #require(approved.document.file)
  #expect(approvedFile.keyboardActivations().isEmpty)
}

@Test func `Open Notification preserves the assigned shortcut through activation review`() async throws {
  let edit = try await ConfigurationWriter.prepareEdit(in: snapshot(assigned: true)) {
    try $0.appendNotification(at: address, action: .open)
  }
  let file = try #require(edit.document.file)
  #expect(file.requiresActivationReview)
  let workflow = try file.workflow(at: address)
  guard case let .steps(steps) = file.executionSupport(for: workflow),
        steps.count == 1, case let .openNotification(meta) = steps[0]
  else {
    Issue.record("Expected one Open Notification step")
    return
  }

  #expect(meta.name == "Open Notification")
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: edit.document)
  #expect(approved.document.file?.keyboardActivations().map(\.workflowID) == [address.workflowID])
}

@Test func `appending Dismiss Notification cannot overwrite a newer revision`() async throws {
  let original = try snapshot()
  let dismiss = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.appendDismissNotification(at: address)
  }
  let newer = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.editWorkflow(at: address) { $0.name = "Renamed workflow" }
  }
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  try original.source.write(to: location.url)
  try ConfigurationWriter.save(newer, at: location)

  #expect(throws: ConfigurationWriter.SaveError.conflict) { try ConfigurationWriter.save(dismiss, at: location) }
  #expect(try Data(contentsOf: location.url) == newer.document.source)
}

private func snapshot(assigned: Bool = false) throws -> ConfigurationDocument {
  var workflow = ConfigurationDocument.Workflow(
    id: "workflow",
    name: "Workflow",
    isEnabled: true,
    commands: [originalCommand],
  )
  if assigned {
    workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.control])
  }
  let group = ConfigurationDocument.Group(
    id: "group", name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
  )
  let file = ConfigurationFile(
    configurations: [.init(id: "config", name: "Config", groups: [group])], requiresActivationReview: false,
  )
  return try ConfigurationReader.parse(file.encoded())
}
