import Commands
@testable import Configuration
import Foundation
import Testing

struct ConfigurationActivateLastApplicationCreationTests {
  private static let address = ConfigurationWriter.WorkflowAddress(
    configurationID: "config", groupID: "group", workflowID: "workflow",
  )
  private static let opaquePayload = #"{"futureCommand":{"values":[123456789012345678901234567890]}}"#

  @Test(arguments: [false, true])
  func `Activate Last Application appends typed data and stays manual only`(assigned: Bool) async throws {
    let snapshot = try Self.snapshot(assigned: assigned)
    let originalFile = try #require(snapshot.file)
    let original = try originalFile.workflow(at: Self.address)
    #expect(originalFile.keyboardActivations().map(\.workflowID) == (assigned ? [Self.address.workflowID] : []))
    #expect(originalFile.applicationActivation()?.workflowID == (assigned ? Self.address.workflowID : nil))

    let edit = try await Self.prepareAddition(in: snapshot)
    let file = try #require(edit.document.file)
    let workflow = try file.workflow(at: Self.address)
    #expect(workflow.commands.count == 3)
    #expect(workflow.commands.first?.legacyPayload?.source == Self.opaquePayload)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    #expect(try encoder.encode(Array(workflow.commands.dropLast())) == encoder.encode(original.commands))
    #expect(try encoder.encode(workflow.keyboardActivation) == encoder.encode(original.keyboardActivation))
    #expect(workflow.applicationActivationBundleID == original.applicationActivationBundleID)
    let row = try #require(workflow.commands.last)
    guard case let .activateLastApplication(metadata) = row.content else {
      Issue.record("Expected a typed Activate Last Application row")
      return
    }

    #expect(UUID(uuidString: row.id) != nil)
    #expect(row.name == "Activate Last Application" && row.isEnabled == true)
    #expect(row.kind == "systemCommand" && row.legacyPayload == nil)
    #expect(metadata == Command.Metadata(id: row.id, name: row.name))
    guard case let .steps(steps) = file.executionSupport(for: workflow),
          case let .activateLastApplication(stepMetadata) = steps.last
    else {
      Issue.record("Expected an Activate Last Application execution step")
      return
    }

    #expect(stepMetadata == metadata)
    #expect(file.requiresActivationReview == assigned)
    let approval = try await ConfigurationWriter.prepareActivationApproval(in: edit.document)
    let approved = try #require(approval.document.file)
    #expect(!approved.requiresActivationReview)
    #expect(approved.activationReview().runnableWorkflows.map(\.id) == [Self.address.workflowID])
    #expect(approved.keyboardActivations().isEmpty)
    #expect(approved.applicationActivation() == nil)
  }

  @Test func `Activate Last Application cannot overwrite a newer file revision`() async throws {
    let snapshot = try Self.snapshot(assigned: true)
    let edit = try await Self.prepareAddition(in: snapshot)
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()

    let external = snapshot.source + Data("\n".utf8)
    try external.write(to: location.url)
    #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try ConfigurationWriter.save(edit, at: location)
    }
    #expect(try ConfigurationReader.read(from: location.url) == external)
  }

  private static func snapshot(assigned: Bool) throws -> ConfigurationDocument {
    let opaque = ConfigurationDocument.CommandRow(
      id: "opaque", name: "Disabled legacy command", isEnabled: false, kind: "futureCommand", content: .unsupported,
      legacyPayload: LegacyJSON(opaquePayload),
    )
    var workflow = ConfigurationDocument.Workflow(
      id: address.workflowID, name: "Workflow", isEnabled: true,
      commands: [opaque] + ConfigurationDocument.Workflow.nextWindow.commands,
    )
    if assigned {
      workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.control])
      workflow.applicationActivationBundleID = "com.example.App"
    }
    let group = ConfigurationDocument.Group(
      id: address.groupID, name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
    )
    let file = ConfigurationFile(
      configurations: [.init(id: address.configurationID, name: "Config", groups: [group])],
      requiresActivationReview: false,
    )
    return try ConfigurationReader.parse(file.encoded())
  }

  private static func prepareAddition(in snapshot: ConfigurationDocument) async throws -> ConfigurationWriter.Edit {
    try await ConfigurationWriter.prepareEdit(in: snapshot) {
      try $0.appendActivateLastApplication(at: address)
    }
  }
}
