import Configuration
import Foundation
import Testing

private let address = ConfigurationWriter.WorkflowAddress(
  configurationID: "config", groupID: "group", workflowID: "second",
)

let writerSource = #"""
[{"id":"config","name":"Config","userModes":[],"groups":[{"id":"group","name":"Group","rule":{"kind":"all"},\#
"workflows":[
  {"id":"first","name":"Before"},
  {"id":"second","na\u006de":"Before","execution":"serial","trigger":{"a":[{"b":"\"],}"}]},
   "futureField":0.000000000000000000000000000000000000000000000001234567890,
   "commands":[{"unknownCommand":{"nested":123456789012345678901234567890123456789012345}}]}
]}]}]
"""#

@Test func `codable edit preserves direct legacy fields and opaque payloads`() async throws {
  let snapshot = try await imported(writerSource)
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

@Test func `rename rejects an empty name or ambiguous source`() async throws {
  let snapshot = try await imported(writerSource)
  await #expect(throws: ConfigurationWriter.SaveError.invalidName) {
    try await renamed(snapshot, to: " \n")
  }
  let duplicate = writerSource.replacingOccurrences(of: #""id":"first""#, with: #""id":"second""#)
  let overlapping = try await imported(duplicate)
  await #expect(throws: ConfigurationWriter.SaveError.workflowNotFound) {
    try await renamed(overlapping, to: "After")
  }
  let duplicateField = writerSource.replacingOccurrences(
    of: #""na\u006de":"Before""#,
    with: #""name":"Extra","na\u006de":"Before""#,
  )
  await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try await imported(duplicateField)
  }
}

@Test(arguments: [true, false])
func `failed workflow edit leaves the file unchanged`(throwsDuringEdit: Bool) async throws {
  let snapshot = try await imported(writerSource)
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
  let snapshot = try await imported(writerSource)
  let text = try #require(String(data: snapshot.source, encoding: .utf8))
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

@Test func `application activation is explicitly versioned and never promoted from legacy JSON`() async throws {
  let legacy = writerSource.replacingOccurrences(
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

@Test func `activation review shows supported effects without promoting legacy triggers`() async throws {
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

@Test func `activation approval only changes the flag and refuses A stale revision`() async throws {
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

@Test func `activation approval preserves the raw retained script payload`() async throws {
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

var windowFocusFixtureURL: URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../../Scripts/Fixtures/SavedWindowFocusWorkflow.json")
}

func pendingActivationFixture() async throws -> ConfigurationDocument {
  let fixture = try ConfigurationReader.load(from: windowFocusFixtureURL)
  let legacy = try await imported(writerSource)
  let trigger = legacy.configurations[0].groups[0].workflows[1].trigger
  return try await ConfigurationWriter.prepareEdit(in: fixture) { file in
    file.requiresActivationReview = true
    file.configurations[0].groups[0].workflows.removeAll { $0.id != "window-stack" }
    file.configurations[0].groups[0].workflows[0].trigger = trigger
    file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  }.document
}

func imported(_ json: String) async throws -> ConfigurationDocument {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data(json.utf8).write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }
  return try await ConfigurationWriter.prepareLegacyImport(from: url).document
}

@MainActor func waitFor(_ ready: () -> Bool) async throws {
  let clock = ContinuousClock()
  let deadline = clock.now + .seconds(3)
  while !ready(), clock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(ready())
}

func renamed(_ snapshot: ConfigurationDocument, to name: String) async throws -> ConfigurationWriter.Edit {
  try await ConfigurationWriter.prepareEdit(in: snapshot) { file in
    try file.editWorkflow(at: address) { $0.name = name }
  }
}
