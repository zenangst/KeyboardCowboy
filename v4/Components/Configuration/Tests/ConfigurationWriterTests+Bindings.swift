import Configuration
import Foundation
import Testing

@Test func `keyboard activation requires an explicit supported chord`() async throws {
  let legacy = writerSource.replacingOccurrences(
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

@Test func `keyboard activation rejects conflicts without disabling independent chords`() throws {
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

@Test func `two chord activation is explicit and does not shadow existing chords`() async throws {
  let legacy = writerSource.replacingOccurrences(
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

@Test func `leader requires an exact app and cannot shadow ordinary sequences`() throws {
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

@Test func `saved V 4 two chord binding decodes and encodes as an array`() throws {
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

@Test func `longer sequences validate every chord and respect shorter app scoped claims`() throws {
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

@Test func `keyboard activation scopes conflicts and global fallback to the exact app`() throws {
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

@Test func `activation review includes saved window focus commands`() throws {
  let fixture = try ConfigurationReader.load(from: windowFocusFixtureURL)
  let file = try #require(fixture.file)
  #expect(file.activationReview().runnableWorkflows.map(\.id) ==
    ["window-stack", "previous-in-stack", "next-in-space", "previous-in-space"])
}

@Test func `keyboard modes override ordinary bindings and do not fall through on conflict`() throws {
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
