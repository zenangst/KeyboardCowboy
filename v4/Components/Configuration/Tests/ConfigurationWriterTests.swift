import Configuration
import Foundation
import Testing

private let address = ConfigurationWriter.WorkflowAddress(
  configurationID: "config", groupID: "group", workflowID: "second",
)

private let source = #"""
[{"id":"config","name":"Config","userModes":[],"groups":[{"id":"group","name":"Group","rule":{"kind":"all"},\#
"workflows":[
  {"id":"first","name":"Before"},
  {"id":"second","na\u006de":"Before","execution":"serial","trigger":{"a":[{"b":"\"],}"}]},
   "futureField":0.000000000000000000000000000000000000000000000001234567890,
   "commands":[{"unknownCommand":{"nested":123456789012345678901234567890123456789012345}}]}
]}]}]
"""#

@Test func codableEditPreservesDirectLegacyFieldsAndOpaquePayloads() async throws {
  let snapshot = try await imported(source)
  let name = #"After "quoted" す"#
  let rename = try await renamed(snapshot, to: name)
  let file = try #require(rename.document.file)
  let configuration = try #require(file.configurations.first)
  let group = try #require(configuration.groups.first)
  let workflow = try #require(group.workflows.last)
  #expect(file.schemaVersion == ConfigurationFile.currentVersion)
  #expect(file.requiresActivationReview)
  #expect(configuration.userModes?.source == "[]")
  #expect(group.rule?.source == #"{"kind":"all"}"#)
  #expect(group.workflows.map(\.id) == ["first", "second"])
  #expect(group.workflows.map(\.name) == ["Before", name])
  #expect(workflow.execution == "serial")
  #expect(workflow.trigger?.source == #"{"a":[{"b":"\"],}"}]}"#)
  #expect(workflow.legacyFields?["futureField"]?
    .source == "0.000000000000000000000000000000000000000000000001234567890")
  let command = try #require(workflow.commands.first)
  #expect(command.legacyPayload?
    .source == #"{"unknownCommand":{"nested":123456789012345678901234567890123456789012345}}"#)
  guard case .unsupported = command.content else {
    Issue.record("Preserving an unsupported command must not make it runnable")
    return
  }
}

@Test func renameRejectsAnEmptyNameOrAmbiguousSource() async throws {
  let snapshot = try await imported(source)
  await #expect(throws: ConfigurationWriter.SaveError.invalidName) {
    try await renamed(snapshot, to: " \n")
  }
  let duplicate = source.replacingOccurrences(of: #""id":"first""#, with: #""id":"second""#)
  let overlapping = try await imported(duplicate)
  await #expect(throws: ConfigurationWriter.SaveError.workflowNotFound) {
    try await renamed(overlapping, to: "After")
  }
  let duplicateField = source.replacingOccurrences(
    of: #""na\u006de":"Before""#,
    with: #""name":"Extra","na\u006de":"Before""#
  )
  await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try await imported(duplicateField)
  }
}

@Test(arguments: [true, false])
func failedWorkflowEditLeavesTheFileUnchanged(throwsDuringEdit: Bool) async throws {
  let snapshot = try await imported(source)
  var file = try #require(snapshot.file)
  let original = file
  #expect(throws: ConfigurationWriter.SaveError.invalidName) {
    try file.editWorkflow(at: address) { workflow in
      workflow.name = " "
      workflow.commands = []
      if throwsDuringEdit { throw ConfigurationWriter.SaveError.invalidName }
    }
  }
  let unchanged = try #require(file.configurations.first?.groups.first?.workflows.last)
  let before = try #require(original.configurations.first?.groups.first?.workflows.last)
  #expect(unchanged.name == before.name)
  #expect(unchanged.commands.count == before.commands.count)
}

@Test func `a future command payload does not hide other workflows or allow a lossy save`() async throws {
  let snapshot = try await imported(source)
  let text = String(decoding: snapshot.source, as: UTF8.self)
  let future = text.replacingOccurrences(of: #""unsupported" : {"#, with: #""futureResize" : {"edge":"diagonal""#)
  try #require(future != text)
  let document = try ConfigurationReader.parse(Data(future.utf8))
  let workflows = try #require(document.configurations.first?.groups.first?.workflows)
  #expect(workflows.map(\.id) == ["first", "second"])
  guard case .invalid = workflows.last?.commands.first?.content else {
    Issue.record("Expected an unresolved command")
    return
  }
  guard case .unsupported = workflows.last?.executionSupport else {
    Issue.record("Future commands must not run")
    return
  }

  #expect(document.source == Data(future.utf8))
  await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try await renamed(document, to: "After")
  }
}

@Test func applicationActivationIsExplicitlyVersionedAndNeverPromotedFromLegacyJSON() async throws {
  let legacy = source.replacingOccurrences(
    of: #""id":"first""#, with: #""id":"first","applicationActivationBundleID":"com.example.fixture""#,
  )
  let imported = try await imported(legacy)
  let workflow = try #require(imported.configurations.first?.groups.first?.workflows.first)
  #expect(workflow.applicationActivationBundleID == nil)
  #expect(workflow.legacyFields?["applicationActivationBundleID"]?.source == #""com.example.fixture""#)

  let edit = try await ConfigurationWriter.prepareEdit(in: imported) { file in
    try file.editWorkflow(at: address) { $0.applicationActivationBundleID = "com.example.fixture" }
  }
  let rename = try await renamed(edit.document, to: "After")
  #expect(rename.document.configurations.first?.groups.first?.workflows.last?.applicationActivationBundleID
    == "com.example.fixture")
  #expect(rename.document.file?.requiresActivationReview == true)
}

@Test func activationReviewShowsSupportedEffectsWithoutPromotingLegacyTriggers() async throws {
  let pending = try await pendingActivationFixture()
  let file = try #require(pending.file)
  #expect(file.requiresActivationReview)
  let review = file.activationReview()
  #expect(review.runnableWorkflows.map(\.id) == ["window-stack"])
  #expect(review.legacyTriggerWorkflows.map(\.id) == ["window-stack"])
  #expect(review.applicationActivation?.bundleIdentifier == "com.example.fixture")

  var ambiguous = file
  let workflow = ambiguous.configurations[0].groups[0].workflows[0]
  ambiguous.configurations[0].groups[0].workflows.append(workflow)
  #expect(ambiguous.activationReview().runnableWorkflows.isEmpty)
  #expect(ambiguous.activationReview().applicationActivation == nil)

  var multiStep = file
  multiStep.configurations[0].groups[0].workflows[0].commands += workflow.commands
  #expect(multiStep.activationReview().runnableWorkflows.map(\.id) == ["window-stack"])
  #expect(multiStep.activationReview().applicationActivation == nil)
}

@Test func activationApprovalOnlyChangesTheFlagAndRefusesAStaleRevision() async throws {
  let pending = try await pendingActivationFixture()
  let approval = try await ConfigurationWriter.prepareActivationApproval(in: pending)
  let approved = try #require(approval.document.file)
  #expect(!approved.requiresActivationReview)
  var expected = try #require(JSONSerialization.jsonObject(with: pending.source) as? [String: Any])
  expected["requiresActivationReview"] = false
  #expect(try NSDictionary(dictionary: expected).isEqual(JSONSerialization.jsonObject(with: approval.document.source)))

  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let changed = pending.source + Data("\n".utf8)
  try changed.write(to: location.url)
  #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try ConfigurationWriter.save(approval, at: location)
  }
  #expect(try Data(contentsOf: location.url) == changed)
  try pending.source.write(to: location.url)
  try ConfigurationWriter.save(approval, at: location)
  #expect(try ConfigurationReader.load(from: location.url).file?.requiresActivationReview == false)
}

@Test func activationApprovalPreservesTheRawRetainedScriptPayload() async throws {
  let legacy = """
  [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"workflow","name":"Workflow","commands":[
      {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"printf 'kept'"}},"meta":{"id":"script","name":"Script",\
  "enabled":true},"future":1.2300}}
    ]}
  ]}]}]
  """
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data(legacy.utf8).write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let originalPayload = try #require(pending.file?.configurations[0].groups[0].workflows[0].commands[0].legacyPayload?
    .source)
  let approval = try await ConfigurationWriter.prepareActivationApproval(in: pending)
  let approved = try #require(approval.document.file)

  #expect(!approved.requiresActivationReview)
  #expect(approved.configurations[0].groups[0].workflows[0].commands[0].legacyPayload?.source == originalPayload)
  var expected = try #require(JSONSerialization.jsonObject(with: pending.source) as? [String: Any])
  expected["requiresActivationReview"] = false
  #expect(try NSDictionary(dictionary: expected).isEqual(JSONSerialization.jsonObject(with: approval.document.source)))
}

@Test func keyboardActivationRequiresAnExplicitSupportedChord() async throws {
  let legacy = source.replacingOccurrences(
    of: #""id":"first""#,
    with: #"""
    "id":"first","keyboardActivation":{"keyCode":98,"modifiers":["control"],\#
    "bundleIdentifier":"com.example.fixture"},"keyboardModeActivation":{"keyCode":98,"modifiers":["control"],\#
    "modeID":"layout"}
    """#,
  )
  let imported = try await imported(legacy)
  #expect(imported.file?.keyboardActivations().isEmpty == true)
  #expect(imported.configurations[0].groups[0].workflows[0].legacyFields?["keyboardActivation"] != nil)
  #expect(imported.configurations[0].groups[0].workflows[0].legacyFields?["keyboardModeActivation"] != nil)
  #expect(imported.file?.keyboardModeIDs.isEmpty == true)

  let pending = try await pendingActivationFixture()
  var file = try #require(pending.file)
  file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 98, modifiers: [.control, .option])
  let rule = try #require(file.activationReview().keyboardActivations.first)
  #expect(rule.workflowID == "window-stack")
  #expect(rule.chord.keyCode == 98)
  #expect(rule.chord.modifiers == [.control, .option])

  var ambiguous = file
  let workflow = ambiguous.configurations[0].groups[0].workflows[0]
  ambiguous.configurations[0].groups[0].workflows.append(workflow)
  #expect(ambiguous.keyboardActivations().isEmpty)

  file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 98, modifiers: [.shift])
  #expect(file.keyboardActivations().isEmpty)
}

@Test func keyboardActivationRejectsConflictsWithoutDisablingIndependentChords() throws {
  let document = try ConfigurationReader.load(from: windowFocusFixtureURL)
  var file = try #require(document.file)
  var workflows = file.configurations[0].groups[0].workflows
  workflows[0].keyboardActivation = .init(keyCode: 98, modifiers: [.control, .option])
  workflows[1].keyboardActivation = .init(keyCode: 98, modifiers: [.option])
  workflows[2].keyboardActivation = .init(keyCode: 100, modifiers: [.control, .option])
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.activationReview().keyboardActivations.map(\.workflowID) ==
    ["window-stack", "previous-in-stack", "next-in-space"])

  workflows[1].keyboardActivation = .init(keyCode: 98, modifiers: [.option, .control])
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardActivations().map(\.workflowID) == ["next-in-space"])

  // Duplicate workflow IDs remain ambiguous even if their chords differ.
  var duplicate = workflows[2]
  duplicate.keyboardActivation = .init(keyCode: 101, modifiers: [.control])
  file.configurations[0].groups[0].workflows.append(duplicate)
  #expect(file.keyboardActivations().isEmpty)
}

@Test func twoChordActivationIsExplicitAndDoesNotShadowExistingChords() async throws {
  let legacy = source.replacingOccurrences(
    of: #""id":"first""#,
    with: #"""
    "id":"first","keyboardSequenceActivation":{"first":{"keyCode":12,"modifiers":["function"]},\#
    "second":{"keyCode":1,"modifiers":[]}}
    """#,
  )
  let imported = try await imported(legacy)
  let workflow = imported.configurations[0].groups[0].workflows[0]
  #expect(workflow.keyboardSequenceActivation == nil)
  #expect(workflow.legacyFields?["keyboardSequenceActivation"] != nil)

  var file = try #require(ConfigurationReader.load(from: windowFocusFixtureURL).file)
  var workflows = file.configurations[0].groups[0].workflows
  let prefix = ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord(keyCode: 12, modifiers: [.control])
  let suffix = ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord(keyCode: 1, modifiers: [])
  workflows[0].keyboardSequenceActivation = .init(chords: [prefix, suffix])
  workflows[1].keyboardSequenceActivation = .init(chords: [prefix, .init(keyCode: 2, modifiers: [.function])])
  let app = "com.example.fixture"
  workflows[2].keyboardSequenceActivation = .init(chords: [prefix, suffix], bundleIdentifier: app)
  workflows[3].keyboardSequenceActivation = workflows[2].keyboardSequenceActivation
  file.configurations[0].groups[0].workflows = workflows
  let restored = try JSONDecoder().decode(ConfigurationFile.self, from: JSONEncoder().encode(file))
  let routes = restored.activationReview().keyboardSequenceActivations
  #expect(routes.map(\.workflowID) == [workflows[0].id, workflows[1].id])
  #expect(routes.first?.excludedBundleIdentifiers == [app])
  #expect(restored.keyboardActivations().isEmpty)

  workflows[3].keyboardSequenceActivation = nil
  workflows[3].keyboardModeActivation = .init(keyCode: 12, modifiers: [.control], modeID: "layout")
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardSequenceActivations().isEmpty)
  #expect(file.keyboardActivations(activeModeID: "layout").map(\.workflowID) == [workflows[3].id])
}

@Test func leaderRequiresAnExactAppAndCannotShadowOrdinarySequences() throws {
  var file = try #require(ConfigurationReader.load(from: windowFocusFixtureURL).file)
  var workflows = file.configurations[0].groups[0].workflows
  let first = ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord(keyCode: 12, modifiers: [.function])
  let second = ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord(keyCode: 1, modifiers: [.function])
  let app = "com.example.fixture"
  workflows[0].keyboardSequenceActivation = .init(chords: [first, second], leaderKey: true)
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardSequenceActivations().isEmpty)

  workflows[0].keyboardSequenceActivation = .init(chords: [first, second], bundleIdentifier: app, leaderKey: true)
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardSequenceActivations().first?.sequence.leaderKey == true)

  workflows[1].keyboardSequenceActivation = .init(chords: [first, second])
  file.configurations[0].groups[0].workflows = workflows
  let ordinary = file.keyboardSequenceActivations()
  #expect(ordinary.map(\.workflowID) == [workflows[1].id])
  #expect(ordinary.first?.excludedBundleIdentifiers.isEmpty == true)
}

@Test func savedV4TwoChordBindingDecodesAndEncodesAsAnArray() throws {
  typealias Sequence = ConfigurationDocument.Workflow.KeyboardSequenceActivation
  let original = Data(#"""
  {"first":{"keyCode":12,"modifiers":["control"]},"second":{"keyCode":1,"modifiers":[]},\#
  "bundleIdentifier":"com.example.fixture","leaderKey":true}
  """#.utf8)
  let sequence = try JSONDecoder().decode(Sequence.self, from: original)
  #expect(sequence.chords.map(\.keyCode) == [12, 1])
  #expect(sequence.bundleIdentifier == "com.example.fixture" && sequence.leaderKey == true)
  let data = try JSONEncoder().encode(sequence)
  let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  #expect(json["chords"] != nil && json["first"] == nil && json["second"] == nil)
}

@Test func longerSequencesValidateEveryChordAndRespectShorterAppScopedClaims() throws {
  var file = try #require(ConfigurationReader.load(from: windowFocusFixtureURL).file)
  var workflows = file.configurations[0].groups[0].workflows
  typealias Chord = ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord
  let a = Chord(keyCode: 12, modifiers: [.control])
  let b = Chord(keyCode: 1, modifiers: [])
  let c = Chord(keyCode: 2, modifiers: [])
  let app = "com.example.fixture"
  workflows[0].keyboardSequenceActivation = .init(chords: [a, b, c])
  workflows[1].keyboardSequenceActivation = .init(chords: [a, b], bundleIdentifier: app)
  workflows[2].keyboardSequenceActivation = .init(chords: [a, b, .init(keyCode: 128, modifiers: [])])
  workflows[3].keyboardSequenceActivation = .init(chords: [a, b, .init(keyCode: 3, modifiers: [.shift, .shift])])
  file.configurations[0].groups[0].workflows = workflows
  let routes = file.keyboardSequenceActivations()
  #expect(routes.map(\.workflowID) == [workflows[0].id, workflows[1].id])
  #expect(routes.first?.sequence.chords.map(\.keyCode) == [12, 1, 2])
  #expect(routes.first?.excludedBundleIdentifiers == [app])

  workflows[1].keyboardSequenceActivation = .init(chords: [a, b])
  workflows[2].keyboardSequenceActivation = .init(chords: [a])
  workflows[3].keyboardSequenceActivation = .init(chords: [a] + Array(repeating: c, count: 32))
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardSequenceActivations().map(\.workflowID) == [workflows[1].id])
}

@Test func keyboardActivationScopesConflictsAndGlobalFallbackToTheExactApp() throws {
  let document = try ConfigurationReader.load(from: windowFocusFixtureURL)
  var file = try #require(document.file)
  var workflows = file.configurations[0].groups[0].workflows
  let app = "com.example.fixture"
  let other = "com.example.other"
  let decoder = JSONDecoder()
  workflows[0].keyboardActivation = try decoder.decode(
    ConfigurationDocument.Workflow.KeyboardActivation.self,
    from: Data(#"{"keyCode":98,"modifiers":["control"]}"#.utf8),
  )
  workflows[1].keyboardActivation = try decoder.decode(
    ConfigurationDocument.Workflow.KeyboardActivation.self,
    from: Data(#"{"keyCode":98,"modifiers":["control"],"bundleIdentifier":"com.example.fixture"}"#.utf8),
  )
  workflows[2].keyboardActivation = .init(keyCode: 98, modifiers: [.control], bundleIdentifier: other)
  workflows[3].keyboardActivation = .init(keyCode: 98, modifiers: [.control], bundleIdentifier: "com.example.*")
  file.configurations[0].groups[0].workflows = workflows
  let routes = file.activationReview().keyboardActivations
  #expect(routes.map(\.chord.bundleIdentifier) == [nil, app, other])
  #expect(routes.first?.excludedBundleIdentifiers == [app, other])

  workflows[3].keyboardActivation = .init(keyCode: 98, modifiers: [.control], bundleIdentifier: app)
  file.configurations[0].groups[0].workflows = workflows
  let conflicting = file.keyboardActivations()
  #expect(conflicting.map(\.chord.bundleIdentifier) == [nil, other])
  #expect(conflicting.first?.excludedBundleIdentifiers == [app, other])
}

@Test func activationReviewIncludesSavedWindowFocusCommands() throws {
  let fixture = try ConfigurationReader.load(from: windowFocusFixtureURL)
  let file = try #require(fixture.file)
  #expect(file.activationReview().runnableWorkflows.map(\.id) ==
    ["window-stack", "previous-in-stack", "next-in-space", "previous-in-space"])
}

@Test func keyboardModesOverrideOrdinaryBindingsAndDoNotFallThroughOnConflict() throws {
  let document = try ConfigurationReader.load(from: windowFocusFixtureURL)
  var file = try #require(document.file)
  var workflows = file.configurations[0].groups[0].workflows
  let app = "com.example.fixture"
  func chord(_ mode: String? = nil, in bundle: String? = nil) -> ConfigurationDocument.Workflow.KeyboardActivation {
    .init(keyCode: 98, modifiers: [.control], bundleIdentifier: bundle, modeID: mode)
  }
  workflows[0].keyboardActivation = chord()
  workflows[1].keyboardActivation = chord(in: app)
  workflows[2].keyboardModeActivation = chord("layout")
  workflows[3].keyboardModeActivation = chord("layout", in: app)
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardModeIDs == ["layout"])
  #expect(file.activationReview().keyboardActivations.map(\.workflowID) == workflows.map(\.id))
  #expect(file.keyboardActivations().map(\.workflowID) == [workflows[0].id, workflows[1].id])
  let layout = file.keyboardActivations(activeModeID: "layout")
  #expect(layout.map(\.workflowID) == [workflows[2].id, workflows[3].id])
  #expect(layout.first?.excludedBundleIdentifiers == [app])

  workflows[2].keyboardModeActivation = chord("layout", in: app)
  file.configurations[0].groups[0].workflows = workflows
  let conflict = file.keyboardActivations(activeModeID: "layout")
  #expect(conflict.map(\.workflowID) == [workflows[0].id])
  #expect(conflict.first?.excludedBundleIdentifiers == [app])

  workflows[2].keyboardModeActivation = chord("layout")
  workflows[3].keyboardModeActivation = chord("layout")
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardActivations(activeModeID: "layout").isEmpty)
  #expect(file.keyboardModeIDs == ["layout"])

  workflows[2].keyboardModeActivation = chord("invalid mode")
  workflows[3].keyboardModeActivation = chord()
  file.configurations[0].groups[0].workflows = workflows
  #expect(file.keyboardModeIDs.isEmpty)
}

@Test func `configured keyboard modes keep unavailable bindings visible`() throws {
  let document = try ConfigurationReader.load(from: windowFocusFixtureURL)
  var file = try #require(document.file)
  let configuration = try #require(file.configurations.first)
  let bundle = "com.example.fixture"
  var workflows = configuration.groups[0].workflows
  workflows[0].keyboardActivation = .init(keyCode: 99, modifiers: [.control])
  workflows[1].keyboardModeActivation = .init(keyCode: 98, modifiers: [.control], modeID: "layout")
  workflows[2].keyboardModeActivation = .init(
    keyCode: 98, modifiers: [.control], bundleIdentifier: bundle, modeID: "layout",
  )
  workflows[3].keyboardModeActivation = .init(keyCode: 98, modifiers: [.control], modeID: "disabled")
  workflows[3].isEnabled = false
  file.configurations[0].groups[0].workflows = workflows

  let modes = file.configuredKeyboardModes(in: configuration.id)
  try #require(modes.map(\.id) == ["disabled", "layout"])
  let disabled = try #require(modes[0].bindings.first)
  #expect(disabled.excludedBundleIdentifiers == nil)
  let layout = modes[1].bindings
  try #require(layout.map(\.workflowName) == [workflows[1].name, workflows[2].name])
  #expect(layout[0].excludedBundleIdentifiers == [bundle])
  #expect(layout[1].chord.bundleIdentifier == bundle)
  #expect(file.configuredKeyboardModes(in: "other").isEmpty)

  let legacy = Data(#""[{\"id\":\"legacy\"}]""#.utf8)
  file.configurations[0].userModes = try JSONDecoder().decode(LegacyJSON.self, from: legacy)
  let preserved = file.configuredKeyboardModes(in: configuration.id)
  #expect(preserved.map(\.id) == ["disabled", "layout"])
  #expect(preserved.flatMap(\.bindings).allSatisfy { $0.excludedBundleIdentifiers == nil })

  file.configurations[0].userModes = nil
  file.configurations[0].groups[0].workflows[2].keyboardModeActivation = workflows[1].keyboardModeActivation
  let conflict = try #require(file.configuredKeyboardModes(in: configuration.id).last)
  #expect(conflict.bindings.count == 2)
  #expect(conflict.bindings.allSatisfy { $0.excludedBundleIdentifiers == nil })
}

@Test func explicitKeyboardChordAllowsOrderedFocusCyclesButNotMixedEffects() throws {
  let document = try ConfigurationReader.load(from: windowFocusFixtureURL)
  var file = try #require(document.file)
  let workflows = file.configurations[0].groups[0].workflows
  var workflow = workflows[0]
  workflow.keyboardActivation = .init(keyCode: 98, modifiers: [.control, .option])
  workflow.applicationActivationBundleID = "com.example.fixture"
  workflow.commands += workflows[1].commands
  let url = windowFocusFixtureURL.deletingLastPathComponent().appending(path: "SavedWindowFillWorkflow.json")
  let fill = try ConfigurationReader.load(from: url)
  let other = fill.configurations[0].groups[0].workflows[0].commands[0]
  let disabled = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(
    #"{"id":"disabled","name":"Disabled","isEnabled":false,"content":{"unsupported":{}}}"#.utf8,
  ))
  workflow.commands.insert(disabled, at: 1)
  file.configurations[0].groups[0].workflows[0] = workflow

  #expect(file.activationReview().keyboardActivations.map(\.workflowID) == [workflow.id])
  #expect(file.applicationActivation() == nil)
  guard case .steps(let steps) = workflow.executionSupport else {
    Issue.record("Expected an ordered, runnable focus workflow")
    return
  }

  #expect(steps.compactMap { step -> String? in
    guard case .windowFocus(_, let metadata) = step else { return nil }

    return metadata.id
  } == ["stack-command", "previous-in-stack-command"])

  file.configurations[0].groups[0].workflows[0].commands[1] = other
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.activationReview().runnableWorkflows.contains { $0.id == workflow.id })
}

@Test func savedWindowFillSupportsOneEnabledCommandWithoutEnablingTriggers() throws {
  let url = windowFocusFixtureURL.deletingLastPathComponent().appending(path: "SavedWindowFillWorkflow.json")
  let document = try ConfigurationReader.load(from: url)
  var file = try #require(document.file)
  var workflow = file.configurations[0].groups[0].workflows[0]
  guard case .steps(let steps) = workflow.executionSupport, steps.count == 1,
        case .windowTiling(let command) = steps[0] else {
    Issue.record("Expected a runnable Window Fill workflow")
    return
  }

  #expect(command.kind == .fill)
  #expect(command.meta.id == "fill-command")
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["window-fill"])

  workflow.keyboardActivation = .init(keyCode: 0, modifiers: [.control])
  workflow.applicationActivationBundleID = "com.example.fixture"
  file.configurations[0].groups[0].workflows[0] = workflow
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.applicationActivation() == nil)
}

@Test func ordersAllSupportedStepsSkipsDisabledRowsAndRejectsAnEnabledUnsupportedTail() throws {
  let url = windowFocusFixtureURL.deletingLastPathComponent().appending(path: "SavedOrderedWorkflow.json")
  let document = try ConfigurationReader.load(from: url)
  let file = try #require(document.file)
  var workflow = file.configurations[0].groups[0].workflows[0]
  let decoder = JSONDecoder()
  func unknownRow(enabled: Bool) throws -> ConfigurationDocument.CommandRow {
    try decoder.decode(ConfigurationDocument.CommandRow.self, from: Data("""
    {"id":"unknown","name":"Unknown","isEnabled":\(enabled),"content":{"unsupported":{}}}
    """.utf8))
  }
  workflow.commands.insert(try unknownRow(enabled: false), at: 0)
  guard case .steps(let steps) = workflow.executionSupport, steps.count == 3,
        case .windowTiling(let fill) = steps[0],
        case .keyboardSequence(let keys) = steps[1],
        case .windowTiling(let repeatFill) = steps[2] else {
    Issue.record("Expected the three supported commands in saved order")
    return
  }

  #expect(fill.kind == .fill)
  #expect([fill.meta.id, keys.meta.id, repeatFill.meta.id] == ["first-fill", "fixed-keys", "repeat-fill"])
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["fill-then-keys", "window-center"])

  workflow.commands.append(try unknownRow(enabled: true))
  guard case .unsupported = workflow.executionSupport else {
    Issue.record("Expected an unsupported tail to reject the entire workflow")
    return
  }
}

@Test func legacyWindowFillImportsWithApprovalRequiredAndPreservesPayload() async throws {
  let legacy = """
  [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"fill","name":"Fill","commands":[
      {"windowTilingCommand":{"kind":"fill","meta":{"id":"command","name":"Fill","enabled":true},"opaque":[1,2]}}
    ]}
  ]}]}]
  """
  let document = try await imported(legacy)
  let file = try #require(document.file)
  let workflow = file.configurations[0].groups[0].workflows[0]
  #expect(file.requiresActivationReview)
  #expect(workflow.commands[0].legacyPayload?.source.contains(#""opaque":[1,2]"#) == true)
  guard case .steps(let steps) = workflow.executionSupport, steps.count == 1,
        case .windowTiling(let command) = steps[0], command.kind == .fill else {
    Issue.record("Expected the imported Fill to be recognized")
    return
  }
}

@Test func `bulk import approval preserves legacy triggers and does not make unsupported workflows runnable`(
) async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let legacy = home.appendingPathComponent("legacy.json")
  let original = Data(
    source.replacingOccurrences(
      of: #"{"id":"first","name":"Before"}"#,
      with: #"""
      {"id":"first","name":"Fill","commands":[{"windowTilingCommand":{"kind":"fill","meta":{"id":"fill",\#
      "name":"Fill","enabled":true}}}]}
      """#,
    )
    .utf8
  )
  try original.write(to: legacy)
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
  #expect(preview.document.file?.requiresActivationReview == true)

  let approved = try ConfigurationWriter.saveImport(preview, at: location, approveAll: true)
  let file = try #require(approved.file)
  #expect(!file.requiresActivationReview)
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["first"])
  #expect(file.activationReview().legacyTriggerWorkflows.map(\.id) == ["second"])
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardActivations().isEmpty)
  #expect(try Data(contentsOf: location.url) == approved.source)
  #expect(try Data(contentsOf: legacy) == original)
  #expect(throws: ConfigurationWriter.SaveError.importDestinationExists) {
    try ConfigurationWriter.saveImport(preview, at: location, approveAll: true)
  }
  #expect(try Data(contentsOf: location.url) == approved.source)
}

@Test func savedDismissNotificationIsManualOnly() throws {
  let legacy = """
  [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"dismiss","name":"Dismiss notification","commands":[
      {"systemCommand":{"kind":"dismissNotification","meta":{"id":"dismiss-step","name":"Dismiss","enabled":true}}}
    ]}
  ]}]}]
  """
  let document = try ConfigurationReader.parse(Data(legacy.utf8))
  var workflow = document.configurations[0].groups[0].workflows[0]
  workflow.keyboardActivation = .init(keyCode: 0, modifiers: [.control])
  guard case let .steps(steps) = workflow.executionSupport,
        case let .dismissNotification(metadata)? = steps.first else {
    Issue.record("Expected a saved dismiss-notification system step")
    return
  }

  #expect(metadata.id == "dismiss-step")
  var file = try #require(ConfigurationReader.load(from: windowFocusFixtureURL).file)
  file.configurations[0].groups[0].workflows = [workflow]
  #expect(file.keyboardActivations().isEmpty)
}

private var windowFocusFixtureURL: URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../../Scripts/Fixtures/SavedWindowFocusWorkflow.json")
}

@Test func explicitFnChordRunsOneForegroundAppOpenButNotLifecycleOrAppActivation() throws {
  let url = windowFocusFixtureURL.deletingLastPathComponent().appending(path: "SavedAppActivationWorkflow.json")
  var file = try #require(ConfigurationReader.load(from: url).file)
  var workflow = file.configurations[0].groups[0].workflows[0]
  workflow.applicationActivationBundleID = "com.example.fixture"
  file.configurations[0].groups[0].workflows = [workflow]
  let route = try #require(file.keyboardActivations().first)
  #expect(route.chord.modifiers == [.function, .shift])
  #expect(route.chord.consumesInput == true)
  #expect(file.applicationActivation() == nil)
  guard case let .steps(steps) = workflow.executionSupport, case var .application(command)? = steps.first else {
    Issue.record("Expected a native app-open step")
    return
  }

  #expect(command.modifiers == [.switchSpace])

  command.action = .close
  command.modifiers = []
  let payload = String(decoding: try JSONEncoder().encode(command), as: UTF8.self)
  let step = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data("""
  {"id":"close-step","name":"Close","content":{"application":{"_0":\(payload)}}}
  """.utf8))
  workflow.commands = [step]
  file.configurations[0].groups[0].workflows = [workflow]
  #expect(file.keyboardActivations().isEmpty)
}

@Test func explicitKeyboardSequenceIsManualAndDoesNotActivateLegacyPayloads() async throws {
  let url = windowFocusFixtureURL.deletingLastPathComponent().appending(path: "SavedKeyboardSequenceWorkflow.json")
  let document = try ConfigurationReader.load(from: url)
  var file = try #require(document.file)
  guard case .steps(let steps) = file.configurations[0].groups[0].workflows[0].executionSupport, steps.count == 1,
        case .keyboardSequence(let sequence) = steps[0] else {
    Issue.record("Expected an explicit runnable sequence")
    return
  }

  #expect(sequence.keys.map(\.keyCode) == [0, 11])
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["keyboard-sequence"])
  file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 0, modifiers: [.control])
  file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardActivations().isEmpty)

  let legacy = """
  [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"keys","name":"Keys","commands":[
      {"keyboardSequence":{"keys":[{"keyCode":0,"modifiers":[]}],"meta":{"id":"key","name":"Key","enabled":true}}}
    ]}
  ]}]}]
  """
  let importedDocument = try await imported(legacy)
  let row = importedDocument.configurations[0].groups[0].workflows[0].commands[0]
  guard case .unsupported = row.content else {
    Issue.record("Unexpected promotion of a legacy payload")
    return
  }

  #expect(row.legacyPayload?.source.contains("keyboardSequence") == true)
  #expect(importedDocument.file?.requiresActivationReview == true)
}

private func pendingActivationFixture() async throws -> ConfigurationDocument {
  let fixture = try ConfigurationReader.load(from: windowFocusFixtureURL)
  let legacy = try await imported(source)
  let trigger = legacy.configurations[0].groups[0].workflows[1].trigger
  return try await ConfigurationWriter.prepareEdit(in: fixture) { file in
    file.requiresActivationReview = true
    file.configurations[0].groups[0].workflows.removeAll { $0.id != "window-stack" }
    file.configurations[0].groups[0].workflows[0].trigger = trigger
    file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  }.document
}

@Test func saveRejectsStaleBytesAndKeepsOverrideAndV3ReadOnly() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let legacy = location.url.deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("config.json")
  let legacyBytes = Data(source.utf8)
  try legacyBytes.write(to: legacy)
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
  let snapshot = preview.document
  let rename = try await renamed(snapshot, to: "After")
  let override = try ConfigurationLocation.resolve(in: ["--configuration", legacy.path], homeDirectory: home)

  #expect(throws: ConfigurationWriter.SaveError.readOnlyLocation) {
    try ConfigurationWriter.save(rename, at: override)
  }
  try FileManager.default.createSymbolicLink(at: location.url, withDestinationURL: legacy)
  #expect(throws: ConfigurationWriter.SaveError.readOnlyLocation) {
    try ConfigurationWriter.save(rename, at: location)
  }
  try FileManager.default.removeItem(at: location.url)
  #expect(try Data(contentsOf: legacy) == legacyBytes)

  let external = snapshot.source + Data("\n".utf8)
  try external.write(to: location.url)
  #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try ConfigurationWriter.save(rename, at: location)
  }
  #expect(try Data(contentsOf: location.url) == external)

  try FileManager.default.removeItem(at: location.url)
  try ConfigurationWriter.saveImport(preview, at: location)
  try ConfigurationWriter.save(rename, at: location)
  #expect(try Data(contentsOf: location.url) == rename.document.source)
  #expect(try Data(contentsOf: legacy) == legacyBytes)
}

@Test @MainActor func localSaveDoesNotEchoButAnotherObserverAndExternalEditsStillUpdate() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let snapshot = try await imported(source)
  let initial = snapshot.source
  try initial.write(to: location.url)
  let rename = try await renamed(snapshot, to: "After")

  let baseline = ConfigurationReader.Baseline()
  var local: [Data] = []
  var remote: [Data] = []
  let editor = Task {
    await ConfigurationReader.observe(from: location.url, baseline: baseline) {
      if case let .snapshot(document) = $0 { local.append(document.source) }
    }
  }
  let service = Task {
    await ConfigurationReader.observe(from: location.url) {
      if case let .snapshot(document) = $0 { remote.append(document.source) }
    }
  }
  defer {
    editor.cancel()
    service.cancel()
  }

  try await waitFor { local.count == 1 && remote.count == 1 }
  try ConfigurationWriter.save(rename, at: location)
  baseline.acceptLocalSave(rename.document)
  try await waitFor { remote.contains(rename.document.source) }

  let external = initial + Data("\n".utf8)
  try external.write(to: location.url, options: .atomic)
  try await waitFor { local.contains(external) && remote.contains(external) }
  #expect(local == [initial, external])
  #expect(remote == [initial, rename.document.source, external])
  editor.cancel()
  service.cancel()
  await editor.value
  await service.value
}

@Test @MainActor func groupOnlyLegacyImportPublishesPendingReviewAndRefusesRepeatImport() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let legacy = home.appendingPathComponent("groups.json")
  let original = Data(#"[{"id":"group","name":"Group","workflows":[{"id":"workflow","name":"Example"}]}]"#.utf8)
  try original.write(to: legacy)

  var updates: [ConfigurationReader.Update] = []
  let watch = Task {
    await ConfigurationReader.observe(from: location.url) { updates.append($0) }
  }
  defer { watch.cancel() }
  try await waitFor { !updates.isEmpty }
  guard case let .failure(.missingFile(url)) = updates[0] else {
    Issue.record("Expected the observer to start with a missing destination")
    return
  }

  #expect(url == location.url)

  do {
    let discarded = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    #expect(discarded.document.configurations.first?.groups.first?.id == "group")
  }
  try #require(!FileManager.default.fileExists(atPath: location.url.path))
  #expect(try Data(contentsOf: legacy) == original)

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
  try ConfigurationWriter.saveImport(preview, at: location)
  try await waitFor { updates.count >= 2 }
  guard case let .snapshot(document) = updates[1] else {
    Issue.record("Expected the observer to publish the imported snapshot")
    return
  }

  let existing = try Data(contentsOf: location.url)
  #expect(document.source == existing)
  #expect(existing == preview.document.source)
  #expect(document.file?.requiresActivationReview == true)

  #expect(throws: ConfigurationWriter.SaveError.importDestinationExists) {
    try ConfigurationWriter.saveImport(preview, at: location)
  }
  #expect(try Data(contentsOf: location.url) == existing)
  #expect(try Data(contentsOf: legacy) == original)

  watch.cancel()
  await watch.value
}

@Test func refusesToEditLegacyOrDropUnknownVersionedFields() async throws {
  let legacy = try ConfigurationReader.parse(Data(source.utf8))
  await #expect(throws: ConfigurationWriter.SaveError.importRequired) {
    try await renamed(legacy, to: "After")
  }
  let snapshot = try await imported(source)
  let text = String(decoding: snapshot.source, as: UTF8.self)
  let extended = Data(("{\"requiresUpgrade\":true," + text.dropFirst()).utf8)
  let document = try ConfigurationReader.parse(extended)
  await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try await renamed(document, to: "After")
  }
}

@Test(arguments: [
  String.Encoding.utf8, .utf16, .utf16BigEndian, .utf16LittleEndian, .utf32BigEndian, .utf32LittleEndian,
])
func `refuses to rewrite duplicate versioned fields`(encoding: String.Encoding) async throws {
  let snapshot = try await imported(source)
  let text = String(decoding: snapshot.source, as: UTF8.self)
  let clean = try ConfigurationReader.parse(#require(text.data(using: encoding)))
  _ = try await renamed(clean, to: "After")

  let duplicate = text
    .replacingOccurrences(of: #""name" : "Before""#, with: #""name" : "Before", "na\u006de" : "Before""#)
  try #require(duplicate != text)
  let document = try ConfigurationReader.parse(#require(duplicate.data(using: encoding)))

  await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try await renamed(document, to: "After")
  }
}

@Test func importsCheckedInV3FixtureWithoutTouchingIt() async throws {
  let fixture = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../../../../Fixtures/json/designTime.json")
  let original = try Data(contentsOf: fixture)
  let legacy = try ConfigurationReader.parse(original)
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: fixture)
  let file = try #require(preview.document.file)
  let groups = file.configurations.flatMap(\.groups)
  let workflows = groups.flatMap(\.workflows)
  #expect(groups.map(\.id) == legacy.configurations.flatMap(\.groups).map(\.id))
  #expect(workflows.map(\.id) == legacy.configurations.flatMap(\.groups).flatMap(\.workflows).map(\.id))
  #expect(workflows.contains { $0.trigger != nil })
  #expect(workflows.flatMap(\.commands).allSatisfy { $0.legacyPayload != nil })
  #expect(file.requiresActivationReview)
  #expect(try Data(contentsOf: fixture) == original)
}

@Test func failedImportDoesNotCreateTheDestinationOrChangeTheSource() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: home) }
  let legacy = home.appendingPathComponent("broken.json")
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  let malformed = Data("{".utf8)
  try malformed.write(to: legacy)
  await #expect(throws: ConfigurationReader.ReadError.self) {
    try await ConfigurationWriter.prepareLegacyImport(from: legacy)
  }
  #expect(try Data(contentsOf: legacy) == malformed)
  #expect(!FileManager.default.fileExists(atPath: location.url.path))

  let original = Data(source.utf8)
  try original.write(to: legacy)
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
  // The destination directory was not prepared. Publishing must fail cleanly.
  #expect(throws: (any Error).self) {
    try ConfigurationWriter.saveImport(preview, at: location)
  }
  #expect(!FileManager.default.fileExists(atPath: location.url.path))
  #expect(try Data(contentsOf: legacy) == original)
}

private func imported(_ json: String) async throws -> ConfigurationDocument {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data(json.utf8).write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }
  return try await ConfigurationWriter.prepareLegacyImport(from: url).document
}

@MainActor private func waitFor(_ ready: () -> Bool) async throws {
  let clock = ContinuousClock()
  let deadline = clock.now + .seconds(3)
  while !ready() && clock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(ready())
}

private func renamed(_ snapshot: ConfigurationDocument, to name: String) async throws -> ConfigurationWriter.Edit {
  try await ConfigurationWriter.prepareEdit(in: snapshot) { file in
    try file.editWorkflow(at: address) { $0.name = name }
  }
}
