@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private let fixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .appending(path: "../../../Scripts/Fixtures/LegacyRepeatLastWorkflow.json")
  .standardizedFileURL

@Test func `explicit repeat upgrade preserves reviewed fn period and refuses unrepresented options`() async throws {
  let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let row = ConfigurationDocument.CommandRow(
    id: "r", name: "Edited", isEnabled: true, kind: "builtInCommand",
    content: .repeatLastWorkflow(.init(id: "r", name: "Edited")),
    legacyPayload: .init(#"""
    {"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"r","name":"Original","enabled":true}}}
    """#),
  )
  var file = try #require(try EditorFixture.snapshot(commands: [row]).file)
  file.configurations[0].groups[0].workflows[0].trigger = .init(
    #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":".","modifiers":["fn"]}]}}"#,
  )
  file.configurations[0].groups[0].workflows[0].reviewedOriginalKeyCode = 47
  file.requiresActivationReview = false
  let original = try #require(file.reviewedOriginalBindings.first)
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
  let native = try JSONDecoder().decode(ConfigurationFile.self, from: upgraded)
  let workflow = try native.workflow(at: EditorFixture.target)
  #expect(native.requiresActivationReview)
  #expect(throws: ConfigurationFile.RunBlocker.pendingReview) { try native.workflowForRun(workflow.id) }
  let reviewed = try #require(native.reviewedOriginalBindings.first)
  #expect(reviewed.workflowID == original.workflowID && reviewed.chord.keyCode == original.chord.keyCode)
  #expect(reviewed.chord.modifiers == [.function] && reviewed.chord.consumesInput == true)
  #expect(reviewed.chord.bundleIdentifier == nil && reviewed.chord.modeID == nil)
  #expect(workflow.isOrdinaryOriginalKeyboardAction && !workflow.hasOnlyRepeatableCommands)
  #expect(workflow.commands[0].legacyPayload == nil && workflow.commands[0].kind == "repeatLastWorkflow")
  #expect(workflow.commands[0].content.commandMetadata?.name == "Edited")

  var published = try native.withholdingIncompleteWorkflows(layout: layout)
  #expect(published.reviewedOriginalBindings.first?.workflowID == original.workflowID)
  checkCompetingRepeatClaims(published)
  try checkGeneratedRepeatClaims(published, layout: layout)
  for generated in [false, true] {
    published.configurations[0].groups[0].shortcutReservations = [.init(
      id: "reserved", position: 1, isEnabled: true, trigger: nil,
      keyboardBinding: .init(shortcuts: [.init(key: ".", modifiers: generated ? nil : [.function])]),
      generatedModifiers: generated ? [.function] : nil,
    )]
    #expect(published.reviewedOriginalBindings.isEmpty)
  }

  var unknown = row
  unknown.legacyPayload = .init(#"""
  {"builtInCommand":{"kind":{"repeatLastWorkflow":{"extra":true}},"meta":{"id":"r","name":"Original","enabled":true}}}
  """#)
  #expect(unknown.migratedNativeCommand() == nil && !unknown.isPlainRepeatLast)
}

private func checkGeneratedRepeatClaims(
  _ file: ConfigurationFile, layout: KeyCodeSystem.Layout.ShortcutLookup,
) throws {
  for (fields, modifiers) in [
    (#""appToggle\u004dodifiers":["fn","r@","@"]"#, ["fn", "r@", "@"]),
    (#""future":true"#, []),
  ] {
    let archive = LegacyJSON(#"""
    {"bundledCommand":{"kind":{"workspace":{"command":{\#(fields)}}},"meta":{"id":"old","enabled":false}}}
    """#)
    var draft = file
    draft.configurations[0].groups[0].workflows.append(.init(
      id: "workspace", name: "Retired", isEnabled: true, commands: [
        .init(id: "old", name: "", isEnabled: false, kind: "bundledCommand",
              content: .unsupported, legacyPayload: archive),
      ], keyboardBinding: .init(shortcuts: [.init(key: ".", id: "root")]),
    ))
    #expect(draft.reviewedOriginalBindings.isEmpty)
    let saved = try draft.withholdingIncompleteWorkflows(layout: layout)
    let group = saved.configurations[0].groups[0]
    let claim = try #require(group.shortcutReservations?.first)
    #expect(claim.id == "workspace" && claim.position == 1)
    #expect(claim.keyboardBinding?.shortcuts == [.init(key: ".", id: "root")])
    #expect(claim.generatedModifiers?.map(\.rawValue) == modifiers)
    #expect(saved.reviewedOriginalBindings.isEmpty)
  }
}

private func checkCompetingRepeatClaims(_ file: ConfigurationFile) {
  let chord = #"{"key":".","modifiers":["fn"]}"#
  for (path, blocks) in [
    (#"[\#(chord)]"#, true),
    (#"{"shortcuts":[{"key":"x"},\#(chord)]}"#, true),
    (#"[{"key":".","modifiers":["fn"],"modifiers":[]}]"#, true),
    (#"[{"key":".","modifiers":"fn"}]"#, true),
    (#"[{"key":".","modifiers":["r@"]}]"#, false),
  ] {
    var candidate = file
    candidate.configurations[0].groups[0].shortcutReservations = [.init(
      id: "reserved", position: 0, isEnabled: true, trigger: .init(#"{"keyboardShortcuts":\#(path)}"#),
      keyboardBinding: nil, generatedModifiers: nil,
    )]
    #expect(candidate.reviewedOriginalBindings.isEmpty == blocks)
  }
}

@Test func `repeat last imports for review but older opaque rows stay inert`() async throws {
  #expect(try ConfigurationReader.load(from: fixture).file == nil)
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: fixture).document
  #expect(pending.file?.requiresActivationReview == true)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  var file = try #require(approved.file)
  #expect(!file.requiresActivationReview)
  let repeatWorkflow = file.configurations[0].groups[0].workflows[0]
  guard case .repeatLastWorkflow = file.executionSupport(for: repeatWorkflow) else {
    Issue.record("Expected a standalone Repeat Last plan")
    return
  }

  #expect(repeatWorkflow.commands[0].legacyPayload == nil && repeatWorkflow.commands[0].kind == "repeatLastWorkflow")
  #expect(!repeatWorkflow.hasOnlyRepeatableCommands)
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["repeat", "open", "last-app"])

  let opaque = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(#"""
  {"id":"old","name":"Repeat Last","kind":"builtInCommand","content":{"unsupported":{}}}
  """#.utf8))
  var oldImport = opaque
  oldImport.legacyPayload = .init(#"""
  {"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"old","name":"Repeat Last","enabled":true}}}
  """#)
  file.configurations[0].groups[0].workflows[0].commands = [oldImport]
  let reopened = try ConfigurationReader.parse(JSONEncoder().encode(file))
  #expect(reopened.file?.activationReview().runnableWorkflows.map(\.id) == ["open", "last-app"])
}

@Test func `repeat last only installs an explicit ordinary chord and rejects mixed or nested runs`() async throws {
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: fixture).document
  var file = try #require(pending.file)
  var workflows = file.configurations[0].groups[0].workflows
  workflows[0].applicationActivationBundleID = "com.example.fixture"
  #expect(file.keyboardActivations().isEmpty)

  workflows[0].keyboardSequenceActivation = .init(chords: [
    .init(keyCode: 1, modifiers: [.control]), .init(keyCode: 2, modifiers: []),
  ])
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardSequenceActivations().isEmpty)

  workflows[0].keyboardSequenceActivation = nil
  workflows[0].keyboardModeActivation = .init(keyCode: 1, modifiers: [.control], modeID: "test")
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardActivations(activeModeID: "test").isEmpty)

  workflows[0].keyboardModeActivation = nil
  workflows[0].keyboardActivation = .init(keyCode: 1, modifiers: [.control])
  let call = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(#"""
  {"id":"call","name":"Call","content":{"runWorkflow":{"_0":{"workflowID":"repeat","meta":{"id":"call","name":"Call",\#
  "enabled":true}}}}}
  """#.utf8))
  workflows[1].commands = [call]
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardActivations().map(\.workflowID) == ["repeat"])
  guard case .unsupported = file.executionSupport(for: workflows[1]) else {
    Issue.record("A nested caller planned Repeat Last")
    return
  }

  workflows[0].commands.append(workflows[2].commands[0])
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardActivations().isEmpty)
  guard case .unsupported = file.executionSupport(for: workflows[0]) else {
    Issue.record("A mixed workflow planned Repeat Last")
    return
  }
}

@Test(arguments: [
  ("builtInCommand", #"{"repeatLastWorkflow":{"unknown":true}}"#),
  ("bundledCommand", #"{"unknown":{}}"#),
  ("systemCommand", #""missionControl""#),
  ("windowFocusCommand", #""moveFocusToNextWindowInStack""#),
  ("windowManagementCommand", #"{"center":{}}"#),
])
func `disabled legacy disqualifiers remain in repeat eligibility`(kind: String, action: String) throws {
  let source = Data(#"""
  [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"workflow","name":"Workflow","commands":[
      {"openCommand":{"path":"/Applications","meta":{"id":"open","name":"Open","enabled":true}}},
      {"\#(kind)":{"kind":\#(action),"meta":{"id":"disabled","name":"Disabled","enabled":false}}}
    ]}
  ]}]}]
  """#.utf8)
  let document = try ConfigurationReader.parse(source)
  let workflow = document.configurations[0].groups[0].workflows[0]
  #expect(workflow.commands[1].isEnabled == false)
  guard case let .steps(steps) = workflow.executionSupport else {
    Issue.record("The disabled row should not prevent ordinary execution")
    return
  }

  #expect(steps.count == 1)
  #expect(!workflow.hasOnlyRepeatableCommands)
}
