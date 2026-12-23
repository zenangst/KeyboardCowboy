import Commands
@testable import Configuration
import Foundation
import Testing

struct UIElementButtonAuthoringTests {
  private static let address = ConfigurationWriter.WorkflowAddress(
    configurationID: "config", groupID: "group", workflowID: "workflow",
  )

  @Test(arguments: ["valid", "disabled", "bound", "edited", "unknown", "duplicate", "reversed"])
  func `pop up and static text migration requires the complete original pair`(_ scenario: String) throws {
    let rows = [true, false].map { popup -> ConfigurationDocument.CommandRow in
      let id = popup || scenario == "duplicate" ? "a" : "b"
      let role: Command.UIElement.Role = popup ? .popUpButton : .staticText
      let property: Command.UIElement.Property = popup ? .identifier : .value
      let extra = !popup && scenario == "unknown" ? #","extra":true"# : ""
      let archive = """
      {"uiElementCommand":{"meta":{"id":"\(id)","enabled":true,"name":""},"predicates":[
      {"id":"p\(id)","kind":"\(role.rawValue)","properties":["\(property.rawValue)"],
      "compare":{"equals":{}},"value":" Exact "\(extra)}]}}
      """
      let command = Command.UIElement(
        role: role, property: property, value: !popup && scenario == "edited" ? "Exact" : " Exact ",
        meta: .init(id: id),
      )
      return .init(
        id: id, name: "", isEnabled: popup || scenario != "disabled", kind: "uiElementCommand",
        content: .uiElement(command), legacyPayload: .init(archive),
      )
    }
    let file = try #require(EditorFixture.snapshot(commands: rows).file)
    var workflow = try file.workflow(at: EditorFixture.target)
    workflow.execution = "concurrent"
    if scenario == "bound" { workflow.keyboardActivation = .init(keyCode: 1, modifiers: [.control]) }
    if scenario == "reversed" { workflow.commands.reverse() }
    if scenario == "valid" {
      let converted = try #require(workflow.migratedUIElements)
      #expect(converted.compactMap { $0.editableUIElementButton?.predicateID } == ["pa", "pb"])
    } else {
      #expect(workflow.migratedUIElements == nil)
    }
  }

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

  @Test func `ordered keyboard titles keep their identities and require review after editing`() throws {
    var file = try #require(try Self.snapshot().file)
    let address = Self.address
    try file.setButtonPredicate(at: address, commandID: nil, predicate: .anyTitle(["A", "B"]))
    let row = try #require(try file.workflow(at: address).commands.first)
    guard case let .buttonPredicate(_, ids, _) = row.content else {
      Issue.record("Missing titles")
      return
    }

    file.requiresActivationReview = false
    try file.setButtonPredicate(at: address, commandID: row.id, predicate: .anyTitle(["B", "A", "C"]))
    let saved = try #require(try ConfigurationReader.parse(file.encoded()).file)
    let workflow = try saved.workflow(at: address)
    #expect(saved.requiresActivationReview && !workflow.executionSupport.isRunnable)
    #expect(workflow.commands.first?.editableButtonPredicate == .anyTitle(["B", "A", "C"]))
    guard case let .buttonPredicate(_, updated, _) = workflow.commands[0].content else {
      Issue.record("Missing edited titles")
      return
    }

    #expect(updated.count == 3 && updated.starts(with: ids))
    #expect(throws: ConfigurationWriter.SaveError.invalidUIElementMatch) {
      try file.setButtonPredicate(at: address, commandID: row.id, predicate: .anyTitle(["A"]))
    }
  }

  @Test(arguments: [true, false])
  func `one enabled menu or button stays a single action after conversion and editing`(menuEnabled: Bool) throws {
    let menu = ConfigurationDocument.CommandRow(
      id: "m", name: "", isEnabled: menuEnabled, kind: "menuBarCommand",
      content: .menuBar(.init(tokens: [.menuItem(name: "File")], meta: .init(id: "m", isEnabled: menuEnabled))),
    )
    let source = """
    {"uiElementCommand":{"meta":{"id":"b","enabled":true,"name":""},"predicates":[
    {"id":"p","kind":"radioButton","properties":["identifier"],"compare":{"equals":{}},"value":"item"}]}}
    """
    let button = ConfigurationDocument.CommandRow(
      id: "b", name: "", isEnabled: !menuEnabled, kind: "uiElementCommand",
      content: .uiElement(.init(
        role: .radioButton, property: .identifier, value: "item", meta: .init(id: "b"),
      )), legacyPayload: LegacyJSON(source),
    )
    var workflow = try #require(try Self.snapshot(commands: menuEnabled ? [button, menu] : [menu, button])
      .file?
      .workflow(at: Self.address))
    workflow.execution = "serial"
    let converted = try #require(workflow.migratedUIElements)
    #expect(converted.allSatisfy { $0.legacyPayload == nil })
    #expect(!ConfigurationFile.canAppendUIElement(to: converted))
    var file = try #require(try Self.snapshot(commands: converted).file)
    try file.setUIElementButton(
      at: Self.address, commandID: "b", role: .radioButton, property: .identifier, value: "updated",
    )
    let edited = try file.workflow(at: Self.address)
    #expect(edited.commands.map(\.id) == workflow.commands.map(\.id))
    #expect(edited.commands.map(\.isEnabled) == workflow.commands.map(\.isEnabled))
    #expect(edited.savedMenuBar == workflow.savedMenuBar)
    #expect(edited.originalButton?.value == (menuEnabled ? nil : "updated"))
    #expect(file.requiresActivationReview)
    try file.setCommandEnabled(true, commandID: menuEnabled ? "b" : "m", at: Self.address)
    let both = try file.workflow(at: Self.address)
    #expect(!both.executionSupport.isRunnable && both.originalButton == nil && both.savedMenuBar == nil)
  }
}

extension UIElementButtonAuthoringTests {
  @Test func `manual menu and two title presses are atomic and never repeatable`() throws {
    var file = try #require(try Self.snapshot().file)
    let address = Self.address
    try file.setMenuBar(at: address, commandID: nil, tokens: [.menuItem(name: "View")], application: nil)
    #expect(throws: ConfigurationWriter.SaveError.invalidUIElementMatch) {
      try file.appendMenuButtons(at: address, first: "First", second: "")
    }
    #expect(try file.workflow(at: address).commands.count == 1)
    try file.appendMenuButtons(at: address, first: "First", second: "Second")
    let workflow = try file.workflow(at: address)
    #expect(file.requiresActivationReview && workflow.executionSupport.isRunnable)
    #expect(!workflow.hasOnlyRepeatableCommands && !workflow.executionSupport.supportsKeyboardActivation)
    #expect(!file.canReorderCommands(at: address))
    let id = workflow.commands[2].id
    file.requiresActivationReview = false
    try file.setUIElementButton(at: address, commandID: id, property: .title, value: " Updated ")
    let saved = try #require(try ConfigurationReader.parse(file.encoded()).file)
    let edited = try saved.workflow(at: address).commands[2].editableUIElementButton
    #expect(saved.requiresActivationReview && edited?.value == " Updated ")
    #expect(edited?.predicateID == workflow.commands[2].editableUIElementButton?.predicateID)
    try file.setCommandEnabled(false, commandID: id, at: address)
    #expect(try !file.workflow(at: address).executionSupport.isRunnable)
    var other = workflow
    other.execution = "concurrent"
    #expect(!other.executionSupport.isRunnable)
    other = workflow
    other.keyboardActivation = .init(keyCode: 12, modifiers: [.control])
    #expect(!other.executionSupport.isRunnable)
  }

  @Test func `button chains edit by identity and reject static text siblings`() throws {
    var file = try #require(try Self.snapshot().file)
    let address = Self.address
    try file.setUIElementButton(at: address, commandID: nil, property: .description, value: "Open")
    try file.setUIElementButton(at: address, commandID: nil, role: .wildcard, property: .identifier, value: "Item")
    let original = try file.workflow(at: address).commands
    try file.setUIElementButton(
      at: address, commandID: original[1].id, role: .radioButton, property: .title, value: "New",
    )
    let saved = try #require(try ConfigurationReader.parse(file.encoded()).file)
    let workflow = try saved.workflow(at: address)
    #expect(workflow.executionSupport.isRunnable)
    #expect(workflow.commands.map(\.id) == original.map(\.id))
    #expect(workflow.commands[0].editableUIElementButton == original[0].editableUIElementButton)
    #expect(workflow.commands[1].editableUIElementButton?.role == .radioButton)
    #expect(workflow.commands.map { $0.editableUIElementButton?.predicateID } ==
      original.map { $0.editableUIElementButton?.predicateID })
    #expect(throws: ConfigurationWriter.SaveError.unsupportedUIElementButton) {
      try file.setUIElementButton(
        at: address, commandID: original[0].id, role: .staticText, property: .value, value: "X",
      )
    }
  }

  @Test(arguments: [Command.UIElement.Role.staticText, .menuButton, .popUpButton, .radioButton, .wildcard])
  func `exact UI roles preserve match bytes and predicate identity`(_ role: Command.UIElement.Role) throws {
    var file = try #require(try Self.snapshot().file)
    let property: Command.UIElement.Property = role == .staticText ? .value : .description
    try file.setUIElementButton(at: Self.address, commandID: nil, role: role, property: property, value: "é")
    let row = try file.workflow(at: Self.address).commands[0]
    let value = "e\u{301}"
    try file.setUIElementButton(at: Self.address, commandID: row.id, role: role, property: property, value: value)
    let saved = try #require(try ConfigurationReader.parse(file.encoded()).file)
    let match = try #require(saved.workflow(at: Self.address).commands[0].editableUIElementButton)
    #expect(match.role == role && match.property == property && match.value.utf8.elementsEqual(value.utf8))
    #expect(match.predicateID != nil && match.predicateID == row.editableUIElementButton?.predicateID)
    #expect(throws: ConfigurationWriter.SaveError.invalidUIElementMatch) {
      try file.setUIElementButton(
        at: Self.address, commandID: row.id, role: role, property: role == .staticText ? .title : .value, value: value,
      )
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
      value: "button.confirm",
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
    #expect(match.meta == command.meta && match.predicateID != nil && match.predicateID == command.predicateID)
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
      commands: commands,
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
