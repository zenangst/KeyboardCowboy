import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@MainActor
struct DisabledSiblingTests {
  typealias Row = ConfigurationDocument.CommandRow
  private let address = EditorFixture.target
  private let menu = Row(
    id: "menu", name: "Daily edit", isEnabled: true, kind: "menuBarCommand",
    content: .menuBar(.init(tokens: [.menuItem(name: "File"), .menuItem(name: "Edited")], meta: .init(id: "menu"))),
  )
  private let match = Row(
    id: "ax", name: "Disabled", isEnabled: false, kind: "uiElementCommand", content: .unsupported,
    legacyPayload: .init(#"""
    {"uiElementCommand":{"meta":{"id":"ax","name":"Original","enabled":true},"predicates":[
    {"id":"predicate","kind":"*","properties":["description"],"compare":{"equals":{}},"value":"Exact "}]}}
    """#),
  )

  private func shell(_ source: String, enabled: Bool) -> Row {
    Row(
      id: "shell", name: "Daily script", isEnabled: false, kind: "scriptCommand", content: .unsupported,
      legacyPayload: .init(#"""
      {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"\#(source)"}},
      "meta":{"id":"shell","name":"Original","enabled":\#(enabled),"delay":15,"variableName":"result"}}}
      """#),
    )
  }

  private func fixture(_ rows: [Row]) throws -> ConfigurationFile {
    var file = try #require(try EditorFixture.snapshot(commands: []).file)
    try file.editWorkflow(at: address) {
      $0.commands = rows
      $0.execution = "serial"
      $0.trigger = .init(#"{"keyboardShortcuts":{"shortcuts":[{"key":"j","modifiers":["@"]}]}}"#)
    }
    file.requiresActivationReview = false
    return file
  }

  @Test func `only an existing owner can promote a disabled opaque match without creating replay`() async throws {
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    var file = try fixture([match, menu])
    let proposed = file.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    let marker = try #require(proposed[address.workflowID])
    for stale in [false, true] {
      if stale {
        file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = .init(keys: [], bundleIdentifier: nil)
      }
      let data = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
      let blocked = try #require(try ConfigurationReader.parse(data).file)
      #expect(blocked.incompleteMigrationWorkflowIDs.contains(address.workflowID))
    }
    file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = marker
    let data = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
    var saved = try #require(try ConfigurationReader.parse(data).file)
    #expect(saved.requiresActivationReview && saved.incompleteMigrationWorkflowIDs.isEmpty)
    #expect(try await ConfigurationWriter.prepareNativeUpgrade(data, layout: layout) == data)
    let workflow = try saved.workflow(at: address)
    #expect(!workflow.hasOnlyRepeatableCommands && workflow.savedMenuBar == menu.editableMenuBarCommand)
    let button = try #require(workflow.commands.first?.editableUIElementButton)
    #expect(button.meta.isEnabled && button.value == "Exact " && button.role == .wildcard)
    #expect(workflow.commands.first?.isEnabled == false && button.predicateID == "predicate")
    saved.requiresActivationReview = false
    #expect(saved.approvedImportedKeyboardRoutes(layout: layout) == [address.workflowID: marker])
    try saved.setUIElementButton(at: address, commandID: "ax", role: .wildcard, property: .description, value: "Edit")
    let updated = try #require(try ConfigurationReader.parse(saved.encoded()).file?.workflow(at: address))
    #expect(!updated.hasOnlyRepeatableCommands && updated.commands[0].editableUIElementButton?.value == "Edit")
  }

  @Test(arguments: [false, true])
  func `fresh key tap preserves only a disabled selection template without consent`(_ enabled: Bool) async throws {
    let source = #"""
    [{"id":"c","name":"C","groups":[{"id":"g","name":"G","workflows":[{
    "id":"w","name":"Tap","execution":"serial",
    "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"j","modifiers":["@"]}]}},
    "commands":[{"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"echo $SELECTED_TEXT\r\n"}},
    "meta":{"id":"shell","name":"","enabled":\#(enabled),"delay":15,"variableName":"result"}}},
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a","modifiers":[]}]}}},
    "meta":{"id":"key","name":"","enabled":true}}},
    {"textCommand":{"kind":{"insertText":{"_0":{"input":"$result","mode":"Typing","actions":[],
    "meta":{"id":"text","name":"","enabled":false}}}}}}]}]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let plan = try ConfigurationWriter.NativePublication(importing: draft, layout: layout)
    let group = try #require(plan.document.file?.configurations.first?.groups.first)
    #expect(plan.report.workflows.first?.withheld == enabled)
    if enabled {
      #expect(group.workflows.isEmpty)
      return
    }
    let workflow = try #require(group.workflows.first)
    #expect(workflow.importedKeyboardRoute == nil && !workflow.hasOnlyRepeatableCommands)
    #expect(workflow.commands.filter(\.isEffectivelyEnabled).map(\.id) == ["key"])
    let row = workflow.commands[0]
    #expect(row.editableShellSource?.source == "echo $SELECTED_TEXT\r\n")
    #expect(row.content.commandMetadata?.variableName == "result" && row.content.commandMetadata?.delay == 15)
    #expect(row.legacyPayload == nil && row.inlineShellRevision == nil && row.keyboardScriptDigest == nil)
    #expect(InlineShellApproval.reviewedSource(row, single: false, keyboard: false) == nil)
  }

  @Test(arguments: ["'$SELECTED_TEXT_SUFFIX'", #"\$SELECTED_TEXT"#, "'$PASTEBOARD_SUFFIX'", "'$PASTEBOARD'"])
  func `event template edits cannot smuggle a second context dependency`(_ extra: String) {
    let source = "printf '$LAST_KEY' \(extra)"
    #expect(!ConfigurationFile.isValidShellTemplateEdit(source))
    #expect(ConfigurationFile.templateKind(source) == nil)
  }

  @Test func `selection template is editable but cannot be enabled approved or replayed`() throws {
    let script = shell(#"printf '$SELECTED_TEXT'\r\n"#, enabled: false)
    var file = try fixture([script, menu])
    let converted = try #require(try file.workflow(at: address).convertingDisabledSiblings)
    try file.editWorkflow(at: address) { $0 = converted }
    let row = converted.commands[0]
    #expect(row.editableShellSource?.source == "printf '$SELECTED_TEXT'\r\n")
    #expect(row.content.commandMetadata?.variableName == "result" && row.content.commandMetadata?.delay == 15)
    #expect(row.editableLiteralInlineShell == nil && !converted.hasOnlyRepeatableCommands)
    #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try file.setCommandEnabled(true, commandID: "shell", at: address)
    }
    for invalid in ["echo $SELECTED_TEXT '$SELECTED_TEXT_SUFFIX'", "echo $SELECTED_TEXT '$PASTEBOARD_SUFFIX'"] {
      #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
        try file.setLiteralInlineShellSource(invalid, commandID: "shell", at: address)
      }
    }
    try file.setLiteralInlineShellSource("echo $SELECTED_TEXT", commandID: "shell", at: address)
    let edited = try file.workflow(at: address).commands[0]
    #expect(!edited.isEffectivelyEnabled && edited.pinnedShell == nil)
    for keyboard in [false, true] {
      #expect(InlineShellApproval.reviewedSource(edited, single: false, keyboard: keyboard) == nil)
    }
    try file.setLiteralInlineShellSource("echo fixture", commandID: "shell", at: address)
    let replaced = try file.workflow(at: address).commands[0]
    #expect(!replaced.isEffectivelyEnabled && replaced.nativeShell?.shellExecution == .shell)
    #expect(replaced.keyboardScriptDigest == nil && replaced.inlineShellRevision != edited.inlineShellRevision)
  }

  @Test(arguments: [false, true])
  func `disabled event template survives both import paths without execution or consent`(_ fresh: Bool) async throws {
    let json = #"""
    [{"id":"c","name":"C","groups":[{"id":"g","name":"G","workflows":[{
    "id":"w","name":"Event","execution":"serial","disabled":true,
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"j","modifiers":["r@"]}]}},
    "commands":[{"textCommand":{"kind":{"insertText":{"_0":{"input":"Text","mode":"Typing","actions":[],
    "meta":{"id":"text","name":"","enabled":true}}}}}},
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a","modifiers":[]}]}}},
    "meta":{"id":"key","name":"","enabled":false}}},
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"echo $LAST_KEY\r\n"}},
    "meta":{"id":"shell","name":"Event","enabled":false,"notification":"bezel"}}}]}]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(json.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(draft.document.file)
    let target = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
    if !fresh {
      try file.editWorkflow(at: target) { $0.commands[2] = shell(#"echo $LAST_KEY\r\n"#, enabled: false) }
      let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
      file = try #require(ConfigurationReader.parse(upgraded).file)
    }
    let published = try file.withholdingIncompleteWorkflows(layout: layout)
    var saved = try #require(ConfigurationReader.parse(published.encoded()).file)
    let workflow = try saved.workflow(at: target)
    #expect(!workflow.isEnabled && !workflow.hasOnlyRepeatableCommands && workflow.importedKeyboardRoute == nil)
    #expect(workflow.commands.map(\.id) == ["text", "key", "shell"])
    #expect(workflow.commands.filter(\.isEffectivelyEnabled).map(\.id) == ["text"])
    let row = workflow.commands[2]
    #expect(row.editableShellSource?.source.utf8.elementsEqual("echo $LAST_KEY\r\n".utf8) == true)
    #expect(row.inlineShellRevision == nil && row.keyboardScriptDigest == nil && row.legacyPayload == nil)
    for keyboard in [false, true] {
      #expect(InlineShellApproval.reviewedSource(row, single: false, keyboard: keyboard) == nil)
    }
    #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try saved.setCommandEnabled(true, commandID: "shell", at: target)
    }
    try saved.setLiteralInlineShellSource("printf '$LAST_KEY'", commandID: "shell", at: target)
    #expect(try saved.workflow(at: target).commands[2].nativeShell == nil)
    try checkDisabledCaller(saved, target)
  }

  private func checkDisabledCaller(
    _ snapshot: ConfigurationFile, _ target: ConfigurationWriter.WorkflowAddress,
  ) throws {
    var file = snapshot
    let caller = ConfigurationDocument.Workflow(id: "caller", name: "Caller", isEnabled: true, commands: [
      .init(id: "call", name: "Call", isEnabled: true, kind: "runWorkflow",
            content: .runWorkflow(.init(workflowID: target.workflowID, meta: .init(id: "call")))),
    ])
    file.configurations[0].groups[0].workflows.append(caller)
    file.requiresActivationReview = false
    #expect(!file.executionSupport(for: caller).isRunnable)
    #expect(throws: ConfigurationFile.RunBlocker.disabled) { try file.workflowForRun(target.workflowID) }
    let row = try file.workflow(at: target).commands[2]
    #expect(InlineShellApproval.reviewedSource(row, single: false, keyboard: false) == nil)
    #expect(InlineShellApproval.reviewedSource(row, single: false, keyboard: true) == nil)
    try file.editWorkflow(at: target) {
      $0.commands[2] = .init(id: row.id, name: row.name, isEnabled: true, kind: row.kind, content: row.content)
    }
    #expect(file.incompleteMigrationWorkflowIDs == [target.workflowID, caller.id])
    #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(file.encoded()) }
  }

  @Test(arguments: [
    #"printf '$LAST_KEY'"#, #"#!/opt/homebrew/bin/fish\necho fixture"#,
    #"#!/usr/bin/env python3\npass"#, #"#!/usr/bin/env -S uv run --script\npass"#,
  ])
  func `disabled context and interpreter scripts cannot become literal siblings`(_ source: String) throws {
    let file = try fixture([menu, shell(source, enabled: false)])
    let workflow = try file.workflow(at: address)
    #expect(workflow.convertingDisabledSiblings == nil)
    #expect(InlineShellApproval.reviewedSource(workflow.commands[1], single: false, keyboard: false) == nil)
  }

  @Test func `disabled shell override and match are atomic and do not transfer script review`() throws {
    let other = Row(
      id: "other", name: "", isEnabled: false, kind: "menuBarCommand",
      content: .menuBar(.init(tokens: [.menuItem(name: "Other")], meta: .init(id: "other"))),
    )
    var file = try fixture([other, match, menu, shell("echo fixture", enabled: true)])
    var original = try file.workflow(at: address)
    let converted = try #require(original.convertingDisabledSiblings)
    let row = converted.commands[3]
    #expect(row.isEnabled == false && row.content.commandMetadata?.isEnabled == true)
    #expect(row.legacyPayload == nil && row.keyboardScriptDigest == nil && row.inlineShellRevision == nil)
    #expect(InlineShellApproval.reviewedSource(row, single: false, keyboard: false) == nil)
    #expect(converted.savedMenuBar == original.savedMenuBar && !converted.hasOnlyRepeatableCommands)
    try file.editWorkflow(at: address) { $0 = converted }
    try file.setUIElementButton(at: address, commandID: "ax", role: .button, property: .description, value: "Changed")
    try file.setCommandEnabled(true, commandID: "shell", at: address)
    let enabled = try file.workflow(at: address).commands[3]
    #expect(enabled.inlineShellRevision != nil && enabled.keyboardScriptDigest == nil)
    original.commands[3] = shell("echo $SELECTED_TEXT", enabled: true)
    #expect(original.convertingDisabledSiblings == nil)
    original.commands[3] = shell("echo $PASTEBOARD", enabled: false)
    #expect(original.convertingDisabledSiblings == nil)
  }
}
