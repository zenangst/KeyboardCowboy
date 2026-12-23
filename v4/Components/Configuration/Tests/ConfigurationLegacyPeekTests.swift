import Commands
@testable import Configuration
import Foundation
import Testing

private let legacyPeek = #"""
{"applicationCommand":{"action":"peek","application":{"bundleIdentifier":"com.example.Peek","bundleName":"Example",\#
"displayName":"Example Peek","path":"/Synthetic/Example.app"},"modifiers":["waitForAppToLaunch","onlyIfNotRunning"],\#
"meta":{"id":"peek","name":"Peek at Example","enabled":true,"delay":0}}}
"""#

private func legacyPeekDocument(_ command: String, configurationFields: String = "", groupFields: String = "") -> Data {
  Data("""
  [{"id":"config","name":"Config",\(configurationFields)"groups":[{"id":"group","name":"Group",\
  \(groupFields)"workflows":[
    {"id":"workflow","name":"Workflow","trigger":{"keyboardShortcuts":{"holdDuration":2}},\
  "keyboardShortcuts":[{"key":"A"}],
    "commands":[\(command)]}
  ]}]}]
  """.utf8)
}

private let peekAddress = ConfigurationWriter.WorkflowAddress(
  configurationID: "config", groupID: "group", workflowID: "workflow",
)

@Test func `retired stage option preserves Peek and does not reverse authored conversions`() async throws {
  let staged = legacyPeek.replacingOccurrences(
    of: #""waitForAppToLaunch""#,
    with: #""addToStage","waitForAppToLaunch""#,
  )
  let data = legacyPeekDocument(staged)
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try data.write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }
  let fresh = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  #expect(try Data(contentsOf: url) == data)
  let base = try #require(fresh.file)
  let row = try base.workflow(at: peekAddress).commands[0]
  guard case let .application(peek) = row.content else { Issue.record("Lost Peek"); return }

  #expect(peek.action == .peek && peek.modifiers == [.onlyIfNotRunning, .waitForAppToLaunch])
  #expect(row.legacyPayload == nil)
  for opaque in [true, false] {
    var old = base
    var converted = peek
    converted.action = .open
    converted.modifiers = [.switchSpace]
    let saved = converted
    try old.editWorkflow(at: peekAddress) {
      $0.commands[0] = .init(
        id: row.id,
        name: row.name,
        isEnabled: row.isEnabled,
        kind: row.kind,
        content: opaque ? .unsupported : .application(saved),
        legacyPayload: LegacyJSON(staged),
      )
    }
    old.requiresActivationReview = false
    let doc = try ConfigurationReader.parse(old.encoded())
    let file = try #require(doc.file)
    guard case let .application(result) = try file.workflow(at: peekAddress).commands[0].content
    else { Issue.record("Lost application"); return }

    #expect(result == (opaque ? peek : converted))
    #expect(file.requiresActivationReview == opaque)
  }
}

@Test(arguments: [#""notification":"unknown","#, #""notification":false,"#, #""extra":1,"#])
func `retired Stage cleanup never activates an opaque Peek with unknown metadata`(_ extra: String) async throws {
  let source = legacyPeek.replacingOccurrences(of: #""delay":0"#, with: extra + #""delay":0"#)
    .replacingOccurrences(of: #""waitForAppToLaunch""#, with: #""addToStage","waitForAppToLaunch""#)
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  try legacyPeekDocument(legacyPeek).write(to: url)
  let document = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  var old = try #require(document.file)
  try old.editWorkflow(at: peekAddress) {
    $0.commands[0] = .init(
      id: "peek", name: "Peek", isEnabled: true, kind: "applicationCommand",
      content: .unsupported, legacyPayload: LegacyJSON(source),
    )
  }
  old.requiresActivationReview = false
  let file = try #require(ConfigurationReader.parse(old.encoded()).file)
  let workflow = try file.workflow(at: peekAddress)
  guard case .unsupported = workflow.commands[0].content, case .unsupported = file.executionSupport(for: workflow)
  else { Issue.record("Unexpected executable Peek"); return }

  #expect(workflow.commands[0].legacyPayload?.source.contains(extra) == true)
}

@Test(arguments: ["unscoped", "configurationModes", "groupModes", "groupRule", "commandEffects"])
func `legacy Peek preserves its envelope and activates only on a newly authored eligible chord`(
  variant: String,
) async throws {
  let command = variant == "commandEffects"
    ? legacyPeek.replacingOccurrences(
      of: #""delay":0"#,
      with: #""delay":1.5,"notification":"capsule","variableName":"result""#,
    )
    : legacyPeek
  let groupFields = switch variant {
  case "groupModes": #""userModes":[],"#
  case "groupRule": #""rule":{"legacy":true},"#
  default: ""
  }
  let data = legacyPeekDocument(
    command,
    configurationFields: variant == "configurationModes" ? #""userModes":[],"# : "",
    groupFields: groupFields,
  )
  let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
  try data.write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let pending = try #require(imported.file)
  let workflow = try pending.workflow(at: peekAddress)
  let row = try #require(workflow.commands.first)
  guard case let .application(peek) = row.content else {
    Issue.record("Expected a typed Peek command")
    return
  }

  #expect(pending.requiresActivationReview)
  #expect(row.id == "peek" && row.name == "Peek at Example" && row.isEnabled == true && row
    .kind == "applicationCommand")
  #expect(row.legacyPayload == nil)
  #expect(peek.action == .peek && peek.application.bundleIdentifier == "com.example.Peek")
  #expect(peek.application.displayName == "Example Peek" && peek.application.path == "/Synthetic/Example.app")
  #expect(peek.modifiers == [.waitForAppToLaunch, .onlyIfNotRunning])
  #expect(peek.meta.id == row.id && peek.meta.name == row.name && peek.meta.isEnabled)
  #expect(peek.meta.delay == (variant == "commandEffects" ? 1.5 : 0))
  #expect(peek.meta.notification == (variant == "commandEffects" ? .capsule : nil))
  #expect(peek.meta.variableName == (variant == "commandEffects" ? "result" : nil))
  #expect(workflow.trigger?.source == #"{"keyboardShortcuts":{"holdDuration":2}}"#)
  #expect(workflow.keyboardShortcuts?.source == #"[{"key":"A"}]"#)
  #expect(!workflow.hasExplicitActivation)
  #expect(!peek.supportsManualExecution)
  #expect(pending.executionSupport(for: workflow).editorRunBlocker == .unsupported)
  #expect(pending.activationReview().legacyTriggerWorkflows.map(\.id) == [workflow.id])
  #expect(pending.activationReview().runnableWorkflows.isEmpty)

  try await checkPeekApproval(imported, variant: variant, workflow: workflow, row: row, peek: peek)
}

private func checkPeekApproval(
  _ imported: ConfigurationDocument, variant: String, workflow: ConfigurationDocument.Workflow,
  row: ConfigurationDocument.CommandRow, peek: Command.Application,
) async throws {
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: imported).document
  var file = try #require(approved.file)
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.keyboardSequenceActivations().isEmpty)
  #expect(file.applicationActivation() == nil)
  if variant != "unscoped" {
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
      try file.setKeyboardShortcut(at: peekAddress, keyCode: 12, modifiers: [.control])
    }
    #expect(try file.encoded() == approved.source)
    if variant != "commandEffects" {
      try file.editWorkflow(at: peekAddress) {
        $0.keyboardActivation = .init(keyCode: 12, modifiers: [.control], consumesInput: true)
      }
      #expect(file.keyboardActivations().isEmpty)
      #expect(file.activationReview().keyboardActivations.isEmpty)
    }
    return
  }

  let edited = try await ConfigurationWriter.prepareEdit(in: approved) {
    try $0.setKeyboardShortcut(at: peekAddress, keyCode: 12, modifiers: [.control])
  }.document
  let editedFile = try #require(edited.file)
  #expect(editedFile.requiresActivationReview)
  let reviewed = try #require(editedFile.activationReview().keyboardActivations.first)
  #expect(reviewed.chord.keyCode == 12 && reviewed.chord.modifiers == [.control] && reviewed.chord
    .consumesInput == true)
  #expect(reviewed.chord.modeID == nil && reviewed.peek?.meta == peek.meta)
  let activated = try await ConfigurationWriter.prepareActivationApproval(in: edited).document
  let activatedFile = try #require(activated.file)
  #expect(!activatedFile.requiresActivationReview)
  #expect(activatedFile.keyboardActivations().map(\.workflowID) == [workflow.id])
  #expect(activatedFile.activationReview().runnableWorkflows.isEmpty)
  let activatedWorkflow = try activatedFile.workflow(at: peekAddress)
  #expect(activatedWorkflow.commands.first?.legacyPayload?.source == row.legacyPayload?.source)
  #expect(activatedWorkflow.trigger?.source == workflow.trigger?.source)
  #expect(activatedWorkflow.keyboardShortcuts?.source == workflow.keyboardShortcuts?.source)
}

@Test(arguments: [
  (#""waitForAppToLaunch""#, #""background""#),
  (#""waitForAppToLaunch""#, #""unknown""#),
  (#""waitForAppToLaunch""#, "42"),
  (#"["waitForAppToLaunch","onlyIfNotRunning"]"#, #""waitForAppToLaunch""#),
  (#""com.example.Peek""#, #""$target""#),
  (#""com.example.Peek""#, #""COM.ZENANGST.KEYBOARDCOWBOY.V4""#),
  (#""bundleName":"Example""#, #""bundleName":true"#),
  (#""displayName":"Example Peek""#, #""displayName":42"#),
])
func `legacy Peek rejects unsupported raw application payloads`(original: String, replacement: String) throws {
  let data = legacyPeekDocument(legacyPeek.replacingOccurrences(of: original, with: replacement))
  let document = try ConfigurationReader.parse(data)
  let row = try #require(document.configurations.first?.groups.first?.workflows.first?.commands.first)
  guard case .unsupported = row.content else {
    Issue.record("Invalid or unsupported Peek should stay opaque")
    return
  }

  #expect(row.kind == "applicationCommand" && row.id == "peek")
}
