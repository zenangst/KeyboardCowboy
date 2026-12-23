import Commands
@testable import Configuration
import Testing

private let target = EditorFixture.target
private typealias Error = ConfigurationWriter.SaveError

private func menuSelectionFile(enabledScript: Bool = false) throws -> ConfigurationFile {
  var file = try #require(EditorFixture.snapshot(commands: []).file)
  try file.setMenuBar(at: target, commandID: nil, tokens: [.menuItem(name: "View")], application: nil)
  try file.appendMenuSelection(at: target, button: "Open", popup: "id", title: " Exact ", key: .init(label: "a"))
  try file.appendInlineShell("printf inert", at: target)
  let id = try #require(try file.workflow(at: target).commands.last?.id)
  if !enabledScript { try file.setCommandEnabled(false, commandID: id, at: target) }
  return file
}

@Test(arguments: ["valid", "enabledScript", "disabledStep", "bound", "changed", "extra", "reversed", "concurrent"])
func `selection migration is atomic and never authorizes a script`(_ scenario: String) throws {
  let file = try menuSelectionFile(enabledScript: scenario == "enabledScript")
  var workflow = try file.workflow(at: target)
  if scenario == "bound" { workflow.keyboardActivation = .init(keyCode: 1, modifiers: [.control]) }
  if scenario == "concurrent" { workflow.execution = "concurrent" }
  for index in 1 ... 3 {
    let row = workflow.commands[index]
    var match = try #require(row.editableUIElementButton)
    let extra = scenario == "extra" && index == 3 ? #","unknown":true"# : ""
    let archive = """
    {"uiElementCommand":{"meta":{"id":"\(row.id)","enabled":true,"name":"\(match.meta.name)"},"predicates":[
    {"id":"p\(index)","kind":"\(match.role.rawValue)","compare":{"equals":{}},
    "properties":["\(match.property.rawValue)"],"value":"\(match.value)"\(extra)}]}}
    """
    match.predicateID = nil
    workflow.commands[index] = .init(
      id: row.id, name: row.name, isEnabled: index != 1 || scenario != "disabledStep", kind: row.kind,
      content: .uiElement(match), legacyPayload: .init(scenario == "changed" ?
        archive.replacingOccurrences(of: " Exact ", with: "Exact") : archive),
    )
  }
  if scenario == "reversed" { workflow.commands.swapAt(1, 2) }
  if scenario == "valid" {
    let converted = try #require(workflow.migratedUIElements)
    #expect(converted.compactMap { $0.editableUIElementButton?.predicateID } == ["p1", "p2", "p3"])
    #expect(converted.last?.inlineShellRevision == workflow.commands.last?.inlineShellRevision)
  } else {
    #expect(workflow.migratedUIElements == nil)
  }
}

@Test func `manual selection keeps its disabled script inert across edits and reload`() throws {
  var file = try menuSelectionFile()
  let workflow = try file.workflow(at: target)
  let shell = try #require(workflow.commands.last)
  #expect(workflow.executionSupport.isRunnable && !workflow.hasOnlyRepeatableCommands)
  #expect(!workflow.executionSupport.supportsKeyboardActivation)
  #expect(!workflow.executionSupport.supportsApplicationActivation)
  #expect(!file.canReorderCommands(at: target))
  #expect(throws: Error.unsupportedSource) { try file.setCommandEnabled(true, commandID: shell.id, at: target) }
  try file.setLiteralInlineShellSource("printf edited", commandID: shell.id, at: target)
  for row in workflow.commands[1 ... 3] {
    let match = try #require(row.editableUIElementButton)
    try file.setUIElementButton(
      at: target, commandID: row.id, role: match.role, property: match.property, value: " Changed ",
    )
  }
  let saved = try #require(ConfigurationReader.parse(file.encoded()).file)
  let edited = try saved.workflow(at: target)
  #expect(saved.requiresActivationReview && edited.commands.map(\.id) == workflow.commands.map(\.id))
  #expect(edited.commands.last?.isEffectivelyEnabled == false)
  #expect(edited.commands.last?.inlineShellRevision != shell.inlineShellRevision)
  #expect(edited.executionSupport.literalInlineShellCommandIDsRequiringApproval.isEmpty)
  for row in edited.commands.dropLast() {
    var copy = saved
    try copy.setCommandEnabled(false, commandID: row.id, at: target)
    #expect(try !copy.workflow(at: target).executionSupport.isRunnable)
  }
}

@Test(arguments: ["valid", "mismatch", "unknown", "disabled", "duplicate", "bound"])
func `a final key never promotes half a menu transition`(_ scenario: String) throws {
  var file = try #require(EditorFixture.snapshot(commands: []).file)
  try file.setMenuBar(at: target, commandID: nil, tokens: [.menuItem(name: "View")], application: nil)
  try file.appendFinalKey(at: target, text: "Text", description: "Press", key: .init(label: "a"))
  var workflow = try file.workflow(at: target)
  if scenario == "bound" { workflow.keyboardActivation = .init(keyCode: 1, modifiers: [.control]) }
  for index in [1, 2] {
    let text = index == 1
    let id = text || scenario == "duplicate" ? "t" : "b"
    let extra = !text && scenario == "unknown" ? #","unknown":true"# : ""
    let value = text ? "Text" : "Press"
    let archive = """
    {"uiElementCommand":{"meta":{"id":"\(id)","enabled":true,"name":""},"predicates":[
    {"id":"p\(index)","kind":"\(text ? "staticText" : "button")","compare":{"equals":{}},
    "properties":["\(text ? "value" : "description")"],"value":"\(value)"\(extra)}]}}
    """
    let command = Command.UIElement(
      role: text ? .staticText : .button, property: text ? .value : .description,
      value: !text && scenario == "mismatch" ? "Edited" : value, meta: .init(id: id),
    )
    workflow.commands[index] = .init(
      id: id, name: "", isEnabled: text || scenario != "disabled", kind: "uiElementCommand",
      content: .uiElement(command), legacyPayload: .init(archive),
    )
  }
  let converted = workflow.migratedUIElements
  if scenario == "valid" {
    let rows = try #require(converted)
    #expect(ConfigurationFile.isFinalKeyChain(rows))
    #expect(rows.compactMap { $0.editableUIElementButton?.predicateID } == ["p1", "p2"])
  } else {
    #expect(converted == nil)
  }
}

@Test(arguments: ["menu", "click", "key-click"])
func `manual final key plans preserve every enabled step and lock playback types`(_ prefix: String) throws {
  var file = try #require(EditorFixture.snapshot(commands: []).file)
  let menu = prefix == "menu"
  if menu {
    try file.setMenuBar(at: target, commandID: nil, tokens: [.menuItem(name: "View")], application: nil)
  } else {
    if prefix == "key-click" {
      try file.setSentKeystrokes(at: target, commandID: nil, keys: [.init(keyCode: 1)])
    }
    try file.setMouseClick(at: target, commandID: nil, kind: .click(.focused(.trailing)))
  }
  let lane = menu ? "serial" : "concurrent"
  try file.editWorkflow(at: target) { $0.execution = lane }
  let before = try file.workflow(at: target).commands
  #expect(ConfigurationFile.canAppendFinalKey(to: before))
  let key = Command.KeyboardSequence.LayoutPlayback.Key(label: "A", modifiers: [.rightShift])
  try file.appendFinalKey(at: target, text: menu ? " Text " : nil, description: " Exact ", key: key)
  let workflow = try file.workflow(at: target)
  let rows = workflow.commands
  try #require(ConfigurationFile.isFinalKeyChain(rows))
  #expect(file.requiresActivationReview && workflow.executionSupport.isRunnable && workflow.execution == lane)
  #expect(!workflow.hasOnlyRepeatableCommands && !workflow.executionSupport.supportsKeyboardActivation)
  #expect(!workflow.executionSupport.supportsApplicationActivation && !file.canReorderCommands(at: target))
  #expect(rows.prefix(before.count).map(\.id) == before.map(\.id))
  #expect(rows.last?.editableKeyboardSequence?.layoutPlayback?.keys == [key])
  #expect(rows[rows.count - 2].editableUIElementButton?.value == " Exact ")
  try checkFinalKeyEdits(file, rows)
  for row in rows {
    var disabled = file
    try disabled.setCommandEnabled(false, commandID: row.id, at: target)
    #expect(try !disabled.workflow(at: target).executionSupport.isRunnable)
  }
}

private func checkFinalKeyEdits(_ original: ConfigurationFile, _ rows: [ConfigurationDocument.CommandRow]) throws {
  var file = original
  let last = try #require(rows.last)
  #expect(throws: Error.unsupportedSentKeystrokes) {
    try file.setSentKeystrokes(at: target, commandID: last.id, keys: [.init(keyCode: 0)])
  }
  let playback = Command.KeyboardSequence.LayoutPlayback(keys: [.init(label: "B")], iterations: 1)
  if rows[0].editableKeyboardSequence != nil {
    #expect(throws: Error.unsupportedSentKeystrokes) {
      try file.setLayoutPlayback(at: target, commandID: rows[0].id, playback: playback)
    }
  }
  if let click = rows.first(where: { $0.editableMouseClick != nil }) {
    #expect(throws: Error.unsupportedMouseClick) {
      try file.setMouseClick(at: target, commandID: click.id, kind: .rightClick(.focused(.leading)))
    }
  }
  let button = rows[rows.count - 2]
  #expect(throws: Error.invalidUIElementMatch) {
    try file.setUIElementButton(at: target, commandID: button.id, property: .title, value: "New")
  }
  #expect(try file.encoded() == original.encoded())
  file.requiresActivationReview = false
  try file.setLayoutPlayback(at: target, commandID: last.id, playback: playback)
  #expect(file.requiresActivationReview)
  try file.setUIElementButton(at: target, commandID: button.id, property: .description, value: "New")
  let saved = try #require(ConfigurationReader.parse(file.encoded()).file)
  let edited = try saved.workflow(at: target).commands
  #expect(edited.map(\.id) == rows.map(\.id))
  #expect(edited.last?.editableKeyboardSequence?.layoutPlayback == playback)
  #expect(edited.compactMap(\.editableUIElementButton).last?.predicateID == button.editableUIElementButton?.predicateID)
}

@Test func `final key creation never leaves a partial chain`() throws {
  var file = try #require(EditorFixture.snapshot(commands: []).file)
  try file.setMouseClick(at: target, commandID: nil, kind: .click(.focused(.center)))
  let before = try file.encoded()
  #expect(throws: Error.invalidUIElementMatch) {
    try file.appendFinalKey(at: target, text: nil, description: " ", key: .init(label: "a"))
  }
  #expect(throws: Error.unsupportedUIElementButton) {
    try file.appendFinalKey(at: target, text: "Text", description: "Button", key: .init(label: "a"))
  }
  #expect(throws: Error.invalidSentKeystrokes) {
    try file.appendFinalKey(at: target, text: nil, description: "Button", key: .init(label: ""))
  }
  #expect(try file.encoded() == before)
  try file.editWorkflow(at: target) { $0.keyboardActivation = .init(keyCode: 1, modifiers: [.control]) }
  #expect(throws: Error.unsupportedUIElementButton) {
    try file.appendFinalKey(at: target, text: nil, description: "Button", key: .init(label: "a"))
  }
}
