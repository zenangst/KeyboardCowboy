import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

struct NativeManualAccessUpgradeTests {
  @Test(arguments: [true, false])
  func `stored upgrade retains the chain without adding manual access`(_ enabled: Bool) async throws {
    let click = Command.Mouse(kind: .click(.focused(.center)), meta: .init(id: "click", name: "Click"))
    let text = Command.UIElement(
      role: .staticText, property: .value, value: "Fixture", meta: .init(id: "read", name: "Read"),
    )
    let archive = #"""
    {"uiElementCommand":{"meta":{"id":"read","name":"Read","enabled":true},"predicates":[
    {"id":"exact","kind":"staticText","compare":{"equals":{}},"properties":["value"],"value":"Fixture"}]}}
    """#
    let snapshot = try EditorFixture.snapshot(commands: [
      .init(id: "click", name: "Click", isEnabled: true, kind: "mouseCommand", content: .mouse(click)),
      .init(id: "read", name: "Read", isEnabled: true, kind: "uiElementCommand", content: .uiElement(text),
            legacyPayload: .init(archive)),
    ])
    let address = EditorFixture.target
    let baseline = try await ConfigurationWriter.prepareEdit(in: snapshot) {
      $0.configurations[0].groups[0].applicationRule = .allow(["org.example.Fixture"])
      try $0.editWorkflow(at: address) { $0.execution = "serial"; $0.isEnabled = enabled }
    }.document
    let previous = try #require(baseline.file)
    #expect(!previous.executionSupport(for: try previous.workflow(at: address)).isRunnable)

    let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    let upgrade = try await ConfigurationWriter.prepareNativeUpgrade(baseline.source, layout: layout)
    let pending = try ConfigurationReader.parse(upgrade)
    #expect(pending.file?.requiresActivationReview == true)
    let reviewed = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let file = try #require(reviewed.file)
    let workflow = try file.workflow(at: address)
    #expect(workflow.isEnabled == enabled)
    #expect(file.configurations[0].groups[0].applicationRule == .allow(["org.example.Fixture"]))
    #expect(workflow.commands.map(\.id) == ["click", "read"])
    #expect(workflow.commands.last?.editableUIElementButton?.predicateID == "exact")
    #expect(!file.executionSupport(for: workflow).isRunnable && !workflow.hasOnlyRepeatableCommands)

    let edited = try await ConfigurationWriter.prepareEdit(in: reviewed) {
      try $0.setWorkflowEnabled(true, at: address)
      try $0.removeCommand("read", at: address)
      try $0.duplicateWorkflow(at: address, withID: "copy")
    }.document
    let reviewedEdit = try await ConfigurationWriter.prepareActivationApproval(in: edited).document
    let editedFile = try #require(reviewedEdit.file)
    for id in [address.workflowID, "copy"] {
      let row = try editedFile.workflowForRun(id)
      #expect(!editedFile.executionSupport(for: row).isRunnable && !row.hasOnlyRepeatableCommands)
    }
  }

  @Test func `stored upgrade preserves plans that still require a separate grant`() async throws {
    let address = EditorFixture.target
    let blank = try EditorFixture.snapshot(commands: [])
    let snapshot = try await ConfigurationWriter.prepareEdit(in: blank) {
      try $0.appendInlineShell(":", at: address)
    }.document
    let before = try #require(snapshot.file)
    let approvals = try before.executionSupport(for: before.workflow(at: address))
      .literalInlineShellCommandIDsRequiringApproval
    #expect(approvals.count == 1)

    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try snapshot.source.write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    let publication = try await ConfigurationWriter.NativePublication(upgrading: url, layout: layout)
    let after = try #require(publication.document.file)
    let workflow = try after.workflow(at: address)
    #expect(workflow.preventsManualExecution != true)
    #expect(after.executionSupport(for: workflow).literalInlineShellCommandIDsRequiringApproval == approvals)

    let addition = try await ConfigurationWriter.prepareNextWindowWorkflow(
      in: publication.document, configurationID: address.configurationID, groupID: address.groupID,
    )
    let edited = try #require(addition.edit.document.file)
    let new = try edited.workflow(at: addition.address)
    #expect(edited.executionSupport(for: new).isRunnable && new.preventsManualExecution != true)
  }
}
