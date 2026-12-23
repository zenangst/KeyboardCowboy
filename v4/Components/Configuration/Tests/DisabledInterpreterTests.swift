import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@MainActor
struct DisabledInterpreterTests {
  private let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")

  @Test(arguments: [true, false])
  func `paired modes retain the disabled fish file without granting script execution`(_ fresh: Bool) async throws {
    let archive = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},
    "source":{"inline":{"_0":"#!/opt/homebrew/bin/fish\necho $x e\u0301\r\n"}},
    "meta":{"id":"s","name":"Fish","enabled":false}}}
    """#
    let a = #"{"id":"a","name":"A","isEnabled":false}"#
    let b = #"{"id":"b","name":"B","isEnabled":false}"#
    let json = #"""
    [{"id":"c","name":"C","userModes":[\#(a),\#(b)],"groups":[{"id":"g","name":"G","workflows":[{
    "id":"w","name":"Pair","execution":"concurrent","trigger":{"keyboardShortcuts":{"holdDuration":0.1,
    "allowRepeat":false,"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"p"},{"key":"s"}]}},
    "commands":[{"builtInCommand":{"kind":{"userMode":{"action":"toggle","mode":\#(a)}},
    "meta":{"id":"on","name":"A","enabled":true,"notification":"capsule"}}},
    {"builtInCommand":{"kind":{"userMode":{"action":"disable","mode":\#(b)}},
    "meta":{"id":"off","name":"B","enabled":true}}},\#(archive)]}]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(json.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(draft.document.file)
    if !fresh {
      try file.editWorkflow(at: address) {
        $0.preventsManualExecution = true
        $0.commands[2] = .init(id: "s", name: "Edited", isEnabled: false, kind: "scriptCommand",
                               content: .unsupported, legacyPayload: .init(archive))
      }
      let before = try file.workflow(at: address)
      #expect(before.importingDisabledCommands(modeIDs: ["a"]) == nil)
      let bytes = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
      file = try #require(ConfigurationReader.parse(bytes).file)
    }
    let pending = try file.withholdingIncompleteWorkflows(layout: layout)
    var saved = try #require(ConfigurationReader.parse(pending.encoded()).file)
    try checkFish(&saved, fresh: fresh)
  }

  private func checkFish(_ file: inout ConfigurationFile, fresh: Bool) throws {
    let workflow = try file.workflow(at: address)
    let row = workflow.commands[2]
    let source = "#!/opt/homebrew/bin/fish\necho $x e\u{301}\r\n"
    #expect(workflow.isEnabled && workflow.commands.map(\.id) == ["on", "off", "s"])
    #expect(workflow.commands.map(\.isEffectivelyEnabled) == [true, true, false])
    #expect(file.executionSupport(for: workflow).isRunnable == fresh)
    #expect(!workflow.hasOnlyRepeatableCommands && !workflow.hasExplicitActivation && file.requiresActivationReview)
    #expect(row.name == (fresh ? "Fish" : "Edited") && row.legacyPayload == nil)
    #expect(row.editableShellSource?.source.utf8.elementsEqual(source.utf8) == true)
    #expect(row.editableLiteralInlineShell == nil && row.keyboardScriptDigest == nil && row.inlineShellRevision == nil)
    for keyboard in [false, true] {
      #expect(InlineShellApproval.reviewedSource(row, single: false, keyboard: keyboard) == nil)
    }
    #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try file.setCommandEnabled(true, commandID: "s", at: address)
    }
    for invalid in ["echo unsafe", "#!/usr/bin/env python3\npass", "#!/opt/homebrew/bin/fish -c\nx", source + "\0"] {
      #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
        try file.setLiteralInlineShellSource(invalid, commandID: "s", at: address)
      }
    }
    try file.setWorkflowEnabled(false, at: address)
    try file.setWorkflowEnabled(true, at: address)
    try file.setLiteralInlineShellSource(source + "# edit", commandID: "s", at: address)
    let saved = try #require(ConfigurationReader.parse(file.encoded()).file)
    let edited = try saved.workflow(at: address).commands[2]
    #expect(edited.editableShellSource?.source == source + "# edit" && !edited.isEffectivelyEnabled)
    #expect(edited.inlineShellRevision == nil && edited.keyboardScriptDigest == nil)
    var partial = saved
    try partial.setCommandEnabled(false, commandID: "off", at: address)
    #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(partial.encoded()) }
    var reordered = saved
    try reordered.moveCommand("s", direction: .up, at: address)
    #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(reordered.encoded()) }
    try file.editWorkflow(at: address) { $0.commands[2].inlineShellRevision = UUID() }
    #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(file.encoded()) }
  }

  @Test(arguments: ["python3", "-S uv run --script"], [true, false])
  func `file interpreter scripts stay editable without authorization or execution`(
    _ interpreter: String, _ fresh: Bool,
  ) async throws {
    let archive = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},
    "source":{"inline":{"_0":"#!/usr/bin/env \#(interpreter)\n# e\u0301\r\n"}},
    "meta":{"id":"s","name":"Original","enabled":true,"notification":"capsule"}}}
    """#
    let json = #"""
    [{"id":"c","name":"C","groups":[{"id":"g","name":"G","workflows":[{
    "id":"w","name":"Script","execution":"serial","disabled":true,
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"k","modifiers":["r@"]}]}},
    "commands":[\#(archive)]}]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(json.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(draft.document.file)
    if !fresh {
      try file.editWorkflow(at: address) {
        $0.commands[0] = .init(id: "s", name: "Edited", isEnabled: true, kind: "scriptCommand",
                               content: .unsupported, legacyPayload: .init(archive))
      }
      let bytes = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
      file = try #require(ConfigurationReader.parse(bytes).file)
    }
    let published = try file.withholdingIncompleteWorkflows(layout: layout)
    var saved = try #require(ConfigurationReader.parse(published.encoded()).file)
    let workflow = try saved.workflow(at: address)
    let row = try #require(workflow.commands.first)
    let shell = try #require(row.editableShellSource)
    #expect(shell.source.utf8.elementsEqual("#!/usr/bin/env \(interpreter)\n# e\u{301}\r\n".utf8))
    #expect(shell.command.meta.notification == .capsule && shell.command.shellExecution == .fileInterpreter)
    #expect(!workflow.isEnabled && row.isEffectivelyEnabled && !workflow.hasOnlyRepeatableCommands)
    #expect(row.name == (fresh ? "Original" : "Edited") && row.legacyPayload == nil)
    #expect(!workflow.hasExplicitActivation && workflow.keyboardBinding != nil)
    #expect(!workflow.executionSupport.isRunnable && row.nativeShell == nil && row.inlineShellRevision == nil)
    try checkRestrictions(&saved, source: shell.source)
  }

  private func checkRestrictions(_ file: inout ConfigurationFile, source: String) throws {
    #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) { try file.setWorkflowEnabled(true, at: address) }
    for invalid in ["echo unsafe", source + "$SELECTED_TEXT", "#!/usr/bin/env python3 -c\npass"] {
      #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
        try file.setLiteralInlineShellSource(invalid, commandID: "s", at: address)
      }
    }
    try file.setLiteralInlineShellSource(source + "pass\n", commandID: "s", at: address)
    let saved = try #require(ConfigurationReader.parse(file.encoded()).file)
    let row = try saved.workflow(at: address).commands[0]
    #expect(row.editableShellSource?.source == source + "pass\n")
    #expect(row.inlineShellRevision == nil && row.keyboardScriptDigest == nil && row.editableLiteralInlineShell == nil)
    for keyboard in [false, true] {
      #expect(InlineShellApproval.reviewedSource(row, single: true, keyboard: keyboard) == nil)
    }
    let caller = ConfigurationDocument.Workflow(id: "caller", name: "Caller", isEnabled: true, commands: [
      .init(id: "call", name: "", isEnabled: true, kind: "runWorkflow",
            content: .runWorkflow(.init(workflowID: "w", meta: .init(id: "call")))),
    ])
    file.configurations[0].groups[0].workflows.append(caller)
    #expect(file.incompleteMigrationWorkflowIDs == ["caller"])
    let blockers = caller.blockingCommandIDs(
      modeIDs: nil, counts: file.workflowIDCounts, withheld: file.incompleteMigrationWorkflowIDs,
      unavailable: file.fileInterpreterWorkflowIDs,
    )
    #expect(blockers == ["call"])
    var forged = saved
    forged.configurations[0].groups[0].workflows[0].commands[0].inlineShellRevision = UUID()
    #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(forged.encoded()) }
    file.configurations[0].groups[0].workflows[0].isEnabled = true
    #expect(file.incompleteMigrationWorkflowIDs == ["w", "caller"])
    #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(file.encoded()) }
  }

  @Test func `interpreter recovery refuses enabled mixed reviewed or lossy rows`() throws {
    let source = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"#!/usr/bin/env python3\npass"}},
    "meta":{"id":"s","name":"Test","enabled":true}}}
    """#
    let row = ConfigurationDocument.CommandRow(
      id: "s", name: "", isEnabled: true, kind: "scriptCommand", content: .unsupported, legacyPayload: .init(source),
    )
    var workflow = ConfigurationDocument.Workflow(
      id: "w", name: "", isEnabled: false, commands: [row], execution: "serial",
    )
    try #require(workflow.importingDisabledInterpreter != nil)
    workflow.isEnabled = true
    #expect(workflow.importingDisabledInterpreter == nil)
    workflow.isEnabled = false
    workflow.commands.append(row)
    #expect(workflow.importingDisabledInterpreter == nil)
    workflow.commands = [row]
    workflow.reviewedOriginalKeyCode = 1
    #expect(workflow.importingDisabledInterpreter == nil)
    workflow.reviewedOriginalKeyCode = nil
    for replacement in [#""id":"s","id":"s""#, #""id":"other""#, #""id":"s","future":0"#] {
      workflow.commands[0].legacyPayload = .init(source.replacingOccurrences(of: #""id":"s""#, with: replacement))
      #expect(workflow.importingDisabledInterpreter == nil)
    }
  }
}
