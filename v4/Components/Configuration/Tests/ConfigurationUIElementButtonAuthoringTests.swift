import Commands
@testable import Configuration
import Foundation
import Testing

struct ConfigurationUIElementButtonAuthoringTests {
  private static let address = ConfigurationWriter.WorkflowAddress(
    configurationID: "config", groupID: "group", workflowID: "workflow",
  )

  @Test(arguments: [Command.UIElement.Property.title, .identifier, .description])
  func `A saved button uses one exact match and requires manual activation review`(
    property: Command.UIElement.Property,
  ) async throws {
    let original = try Self.snapshot(assigned: true)
    let value = "  Confirm  "
    let addition = try await Self.saveButton(in: original, property: property, value: value)
    let file = try #require(addition.document.file)
    let workflow = try file.workflow(at: Self.address)
    let row = try #require(workflow.commands.first)
    let command = try #require(row.editableUIElementButton)
    #expect(workflow.commands.count == 1)
    #expect(row.id == command.meta.id && UUID(uuidString: row.id) != nil)
    #expect(row.name == "UI Element Button" && row.isEnabled == true && row.legacyPayload == nil)
    #expect(command.role == .button && command.property == property && command.value == value)
    #expect(file.requiresActivationReview)
    #expect(file.activationReview().runnableWorkflows.map(\.id) == [workflow.id])
    #expect(file.activationReview().keyboardActivations.isEmpty)
    #expect(file.activationReview().keyboardSequenceActivations.isEmpty)
    #expect(file.activationReview().applicationActivation == nil)
    guard case let .steps(steps) = file.executionSupport(for: workflow),
          steps.count == 1, case let .uiElement(planned) = steps.first
    else {
      Issue.record("Expected one saved UI Element execution step")
      return
    }

    #expect(planned.property == property && planned.value == value)
  }

  @Test func `An older native button without a role decodes and remains editable`() throws {
    let row = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data("""
    {"id":"step","name":"Step","kind":"uiElementCommand","content":{"uiElement":{"_0":{
      "property":"title","value":"Apply","meta":{"id":"step","name":"Step","enabled":true}
    }}}}
    """.utf8))

    #expect(row.editableUIElementButton?.role == .button)
  }

  @Test(arguments: ["", " \t\n", "Apply\u{0000}"])
  func `Creation rejects invalid match values`(value: String) async throws {
    let original = try Self.snapshot()
    await #expect(throws: ConfigurationWriter.SaveError.invalidUIElementMatch) {
      try await Self.saveButton(in: original, value: value)
    }
  }

  @Test func `Button authoring rejects AX Value matches`() async throws {
    let original = try Self.snapshot()
    await #expect(throws: ConfigurationWriter.SaveError.invalidUIElementMatch) {
      try await Self.saveButton(in: original, property: .value, value: "Apply")
    }
  }

  @Test func `A disabled legacy row occupies the workflow and an imported button cannot be edited`() async throws {
    let legacyPayload = LegacyJSON(#"{"uiElementCommand":{"future":[123456789012345678901234567890]}}"#)
    let command = Command.UIElement(property: .title, value: "Original", meta: .init(id: "legacy", name: "Imported"))
    let row = ConfigurationDocument.CommandRow(
      id: "legacy", name: "Imported", isEnabled: false, kind: "uiElementCommand", content: .uiElement(command),
      legacyPayload: legacyPayload,
    )
    let original = try Self.snapshot(commands: [row])
    #expect(row.editableUIElementButton == nil)
    await #expect(throws: ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow) {
      try await Self.saveButton(in: original, value: "New")
    }
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedUIElementButton) {
      try await Self.saveButton(in: original, commandID: row.id, value: "Changed")
    }
  }

  @Test func `A button edit checks the revision and preserves its identity`() async throws {
    let original = try Self.snapshot()
    let addition = try await Self.saveButton(in: original, value: "Confirm")
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: addition.document).document
    let file = try #require(approved.file)
    let row = try #require(file.workflow(at: Self.address).commands.first)
    let command = try #require(row.editableUIElementButton)
    let unchanged = try await Self.saveButton(in: approved, commandID: row.id, value: command.value)
    #expect(unchanged.document.source == approved.source)
    let edit = try await Self.saveButton(
      in: approved,
      commandID: row.id,
      property: .identifier,
      value: "button.confirm"
    )

    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let external = approved.source + Data("\n".utf8)
    try external.write(to: location.url)
    #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try ConfigurationWriter.save(edit, at: location)
    }
    #expect(try ConfigurationReader.read(from: location.url) == external)
    try approved.source.write(to: location.url)
    try ConfigurationWriter.save(edit, at: location)

    let saved = try #require(ConfigurationReader.load(from: location.url).file)
    let updated = try #require(saved.workflow(at: Self.address).commands.first)
    let match = try #require(updated.editableUIElementButton)
    #expect(updated.id == row.id && updated.name == row.name && updated.isEnabled == row.isEnabled)
    #expect(match.meta == command.meta)
    #expect(match.role == .button && match.property == .identifier && match.value == "button.confirm")
    #expect(saved.requiresActivationReview)

    let composed = try Self.snapshot(commands: [updated] + ConfigurationDocument.Workflow.nextWindow.commands)
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedUIElementButton) {
      try await Self.saveButton(in: composed, commandID: updated.id, value: "Different")
    }
  }

  private static func snapshot(
    commands: [ConfigurationDocument.CommandRow] = [], assigned: Bool = false,
  ) throws -> ConfigurationDocument {
    var workflow = ConfigurationDocument.Workflow(
      id: address.workflowID,
      name: "Workflow",
      isEnabled: true,
      commands: commands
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

  private static func saveButton(
    in snapshot: ConfigurationDocument, commandID: String? = nil, property: Command.UIElement.Property = .title,
    value: String,
  ) async throws -> ConfigurationWriter.Edit {
    try await ConfigurationWriter.prepareEdit(in: snapshot) {
      try $0.setUIElementButton(at: address, commandID: commandID, property: property, value: value)
    }
  }
}
