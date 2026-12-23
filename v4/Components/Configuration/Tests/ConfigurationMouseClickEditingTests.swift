import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

struct ConfigurationMouseClickEditingTests {
  private typealias Writer = ConfigurationWriter
  private static let address = EditorFixture.target

  @Test func `pop up identifier and static value stay one ordered manual plan`() throws {
    var file = try #require(EditorFixture.snapshot(commands: []).file)
    let address = Self.address
    try file.editWorkflow(at: address) { $0.execution = "concurrent" }
    try file.setUIElementButton(at: address, commandID: nil, role: .popUpButton, property: .identifier, value: "id")
    #expect(throws: Writer.SaveError.unsupportedUIElementButton) {
      try file.appendMouseText(at: address, values: ["one", "two"])
    }
    try file.appendMouseText(at: address, values: [" First "])
    let workflow = try file.workflow(at: address)
    let rows = workflow.commands
    #expect(workflow.execution == "concurrent" && workflow.executionSupport.isRunnable)
    #expect(!workflow.hasOnlyRepeatableCommands && !workflow.executionSupport.supportsKeyboardActivation)
    #expect(!workflow.executionSupport.supportsApplicationActivation && !file.canReorderCommands(at: address))
    #expect(!ConfigurationFile.canAppendUIElement(to: rows))
    #expect(throws: Writer.SaveError.invalidUIElementMatch) {
      try file.setUIElementButton(at: address, commandID: rows[0].id, property: .title, value: "Wrong")
    }
    for row in rows {
      let element = try #require(row.editableUIElementButton)
      file.requiresActivationReview = false
      try file.setUIElementButton(
        at: address, commandID: row.id, role: element.role, property: element.property, value: " New ",
      )
      file = try #require(ConfigurationReader.parse(file.encoded()).file)
      let edited = try file.workflow(at: address).commands.first { $0.id == row.id }?.editableUIElementButton
      #expect(file.requiresActivationReview && edited?.predicateID == element.predicateID && edited?.value == " New ")
      var disabled = file
      try disabled.setCommandEnabled(false, commandID: row.id, at: address)
      #expect(try !disabled.workflow(at: address).executionSupport.isRunnable)
    }
  }

  @Test(arguments: [[" One "], [" One ", "Two"]])
  func `focused click and exact static text form one manual plan`(_ values: [String]) throws {
    var file = try #require(EditorFixture.snapshot(commands: []).file)
    let address = Self.address
    try file.setMouseClick(at: address, commandID: nil, kind: .click(.focused(.topLeading)))
    try file.appendMouseText(at: address, values: values)
    let workflow = try file.workflow(at: address)
    let clickID = workflow.commands[0].id
    let text = workflow.commands[1]
    #expect(file.requiresActivationReview && workflow.executionSupport.isRunnable)
    #expect(workflow.commands.compactMap(\.editableUIElementButton).map(\.value) == values)
    #expect(!workflow.hasOnlyRepeatableCommands && !workflow.executionSupport.supportsKeyboardActivation)
    #expect(!workflow.executionSupport.supportsApplicationActivation && !file.canReorderCommands(at: address))
    #expect(!ConfigurationFile.canAppendUIElement(to: workflow.commands))
    #expect(throws: Writer.SaveError.unsupportedMouseClick) {
      try file.setMouseClick(at: address, commandID: clickID, kind: .rightClick(.focused(.center)))
    }
    #expect(throws: Writer.SaveError.invalidUIElementMatch) {
      try file.setUIElementButton(at: address, commandID: text.id, property: .title, value: "Different")
    }
    file.requiresActivationReview = false
    try file.setMouseClick(at: address, commandID: clickID, kind: .click(.focused(.bottom)))
    #expect(file.requiresActivationReview)
    file.requiresActivationReview = false
    try file.setUIElementButton(at: address, commandID: text.id, role: .staticText, property: .value, value: "New")
    let saved = try #require(try ConfigurationReader.parse(file.encoded()).file)
    let rows = try saved.workflow(at: address).commands
    #expect(saved.requiresActivationReview && rows.map(\.id) == workflow.commands.map(\.id))
    #expect(rows[1].editableUIElementButton?.predicateID == text.editableUIElementButton?.predicateID)
    #expect(rows[1].editableUIElementButton?.value == "New")
    for row in rows {
      var copy = saved
      try copy.setCommandEnabled(false, commandID: row.id, at: address)
      #expect(try !copy.workflow(at: address).executionSupport.isRunnable)
    }
  }

  @Test func `mouse text creation rejects partial values and explicit activation`() throws {
    var file = try #require(EditorFixture.snapshot(commands: []).file)
    let address = Self.address
    try file.setMouseClick(at: address, commandID: nil, kind: .click(.focused(.center)))
    for values in [[], ["First", " "], ["First", "Second", "Third"]] {
      #expect(throws: Writer.SaveError.invalidUIElementMatch) {
        try file.appendMouseText(at: address, values: values)
      }
    }
    try file.editWorkflow(at: address) { $0.keyboardActivation = .init(keyCode: 1, modifiers: [.control]) }
    #expect(throws: Writer.SaveError.unsupportedUIElementButton) {
      try file.appendMouseText(at: address, values: ["First"])
    }
    #expect(try file.workflow(at: address).commands.count == 1)
  }

  @Test(arguments: [
    Command.Mouse.Anchor.topLeading, .top, .topTrailing, .leading, .center, .trailing, .bottomLeading, .bottom,
    .bottomTrailing,
  ])
  func `all relative click types can be created at every anchor`(_ anchor: Command.Mouse.Anchor) throws {
    let target = Command.Mouse.Target.focused(anchor)
    let kinds: [Command.Mouse.Kind] = [.click(target), .rightClick(target), .doubleClick(target)]
    var file = try #require(EditorFixture.snapshot(commands: []).file)
    for kind in kinds {
      try file.setMouseClick(at: Self.address, commandID: nil, kind: kind)
    }
    let workflow = try file.workflow(at: Self.address)
    #expect(workflow.commands.compactMap(\.editableMouseClick).map(\.kind) == kinds)
    #expect(workflow.commands.allSatisfy { !$0.id.isEmpty && $0.editableMouseClick?.meta.id == $0.id })
    #expect(workflow.executionSupport.isRunnable)
    #expect(!file.requiresActivationReview)
  }

  @Test(arguments: [
    Command.Mouse.Kind.click(.focused(.custom(x: 50, y: 50))),
    .rightClick(.focused(.custom(x: 50, y: 50))),
    .doubleClick(.focused(.custom(x: 50, y: 50))),
  ])
  func `absolute coordinates cannot be authored`(_ kind: Command.Mouse.Kind) throws {
    var file = try #require(EditorFixture.snapshot(commands: []).file)
    try file.setMouseClick(at: Self.address, commandID: nil, kind: .click(.focused(.center)))
    let saved = try file.workflow(at: Self.address).commands[0]
    for id in [nil, saved.id] {
      #expect(throws: Writer.SaveError.unsupportedMouseClick) {
        try file.setMouseClick(at: Self.address, commandID: id, kind: kind)
      }
    }
  }

  @Test(arguments: [
    Command.Mouse.Kind.click(.focused(.center)),
    .rightClick(.focused(.bottomTrailing)),
    .doubleClick(.focused(.topLeading)),
  ])
  func `fresh v3 mouse commands import natively and preserve edits`(_ kind: Command.Mouse.Kind) async throws {
    let source = Data(
      """
      [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[{"id":"target",\
      "name":"Target","commands":[{"mouseCommand":{"kind":\(try kindJSON(kind)),\
      "meta":{"id":"mouse","name":"Mouse","enabled":false,"delay":12,"notification":"capsule",\
      "variableName":"clicked"}}}]}]}]}]
      """.utf8,
    )
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try source.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }

    let imported = try await Writer.prepareLegacyImport(from: url).document
    let row = try #require(imported.file?.workflow(at: Self.address).commands.first)
    #expect(row.legacyPayload == nil)
    #expect(row.editableMouseClick?.kind == kind)
    #expect(row.editableMouseClick?.meta.delay == 12)
    #expect(row.editableMouseClick?.meta.variableName == "clicked")

    let replacement: Command.Mouse.Kind = .rightClick(.focused(.bottom))
    let edited = try await Writer.prepareEdit(in: imported) {
      try $0.setMouseClick(at: Self.address, commandID: row.id, kind: replacement)
      try $0.duplicateCommand(row.id, at: Self.address)
    }
    let rows = try #require(edited.document.file?.workflow(at: Self.address).commands)
    #expect(rows.count == 2)
    #expect(rows[0].id != rows[1].id && !rows[0].isEffectivelyEnabled)
    #expect(rows[0].editableMouseClick?.meta == row.editableMouseClick?.meta)
    #expect(rows.allSatisfy { $0.legacyPayload == nil && $0.editableMouseClick?.kind == replacement })
    #expect(rows.allSatisfy { $0.editableMouseClick?.meta.delay == 12 })

    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    try imported.source.write(to: location.url)
    try Writer.save(edited, at: location)
    let reloaded = try ConfigurationReader.parse(Data(contentsOf: location.url))
    #expect(try reloaded.file?.workflow(at: Self.address).commands.compactMap(\.editableMouseClick).map(\.kind) ==
      [replacement, replacement])
  }

  @Test(arguments: [
    Command.Mouse.Kind.click(.focused(.center)),
    .rightClick(.focused(.center)),
    .doubleClick(.focused(.center)),
  ])
  func `native upgrade retains edited v3 mouse command`(_ kind: Command.Mouse.Kind) async throws {
    let original = Command.Mouse(
      kind: kind,
      meta: .init(delay: 7, id: "mouse", name: "Original", notification: .capsule, variableName: "clicked"),
    )
    let archive = try JSONEncoder().encode(["mouseCommand": original])
    let row = ConfigurationDocument.CommandRow(
      id: "mouse", name: "Mouse", isEnabled: true, kind: "mouseCommand", content: .mouse(original),
      legacyPayload: .init(try #require(String(data: archive, encoding: .utf8))),
    )
    let snapshot = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [row])
    let unchanged = try await Writer.prepareEdit(in: snapshot) {
      try $0.setMouseClick(at: Self.address, commandID: row.id, kind: original.kind)
    }
    #expect(unchanged.document.source == snapshot.source)
    let editedKind: Command.Mouse.Kind = .doubleClick(.focused(.bottomTrailing))
    let edited = try await Writer.prepareEdit(in: snapshot) {
      try $0.setMouseClick(at: Self.address, commandID: row.id, kind: editedKind)
    }
    let file = try #require(edited.document.file)
    #expect(file.requiresActivationReview)
    let workflow = try file.workflow(at: Self.address)
    #expect(workflow.keyboardActivation?.keyCode == 12)
    #expect(workflow.commands[0].legacyPayload?.source == row.legacyPayload?.source)
    #expect(file.activationReview().keyboardActivations.isEmpty)
    let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    let upgraded = try await Writer.prepareNativeUpgrade(edited.document.source, layout: layout)
    let saved = try #require(ConfigurationReader.parse(upgraded).file?.workflow(at: Self.address).commands.first)
    let command = try #require(saved.editableMouseClick)
    #expect(command.kind == editedKind)
    #expect(command.meta.delay == 7 && command.meta.notification == .capsule && command.meta.variableName == "clicked")
    #expect(saved.legacyPayload == nil)
  }

  @Test func `unmodeled archived mouse options prevent editing and promotion`() async throws {
    let command = Command.Mouse(kind: .rightClick(.focused(.top)), meta: .init(id: "mouse", name: "Mouse"))
    let archive = #"""
    {"mouseCommand":{"future":true,"kind":{"rightClick":{"_0":{"focused":{"_0":{"top":{}}}}}},
    "meta":{"id":"mouse","name":"Mouse","enabled":true}}}
    """#
    let row = ConfigurationDocument.CommandRow(
      id: "mouse", name: "Mouse", isEnabled: true, kind: "mouseCommand", content: .mouse(command),
      legacyPayload: .init(archive),
    )
    #expect(row.editableMouseClick == nil && row.migratedNativeCommand() == nil)
    let snapshot = try EditorFixture.snapshot(commands: [row])
    await #expect(throws: Writer.SaveError.unsupportedMouseClick) {
      try await Writer.prepareEdit(in: snapshot) {
        try $0.setMouseClick(at: Self.address, commandID: row.id, kind: .click(.focused(.center)))
      }
    }
  }

  @Test func `custom mouse anchors remain archived and read only`() async throws {
    let command = Command.Mouse(
      kind: .click(.focused(.custom(x: 50, y: 50))),
      meta: .init(id: "mouse", name: "Custom"),
    )
    let payload = try LegacyJSON(String(data: JSONEncoder().encode(["mouseCommand": command]), encoding: .utf8)!)
    let row = ConfigurationDocument.CommandRow(
      id: "mouse", name: "Mouse", isEnabled: true, kind: "mouseCommand", content: .mouse(command),
      legacyPayload: payload,
    )
    let snapshot = try EditorFixture.snapshot(commands: [row])
    #expect(try snapshot.file?.workflow(at: Self.address).commands.first?.editableMouseClick == nil)
    await #expect(throws: Writer.SaveError.unsupportedMouseClick) {
      try await Writer.prepareEdit(in: snapshot) {
        try $0.setMouseClick(at: Self.address, commandID: row.id, kind: .click(.focused(.center)))
      }
    }

    let layout = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    let upgraded = try await Writer.prepareNativeUpgrade(snapshot.source, layout: layout)
    let saved = try #require(ConfigurationReader.parse(upgraded).file?.workflow(at: Self.address).commands.first)
    #expect(saved.editableMouseClick == nil && saved.legacyPayload != nil)
  }

  private func kindJSON(_ kind: Command.Mouse.Kind) throws -> String {
    let encoded = try JSONEncoder().encode(kind)
    return try #require(String(data: encoded, encoding: .utf8))
  }
}
