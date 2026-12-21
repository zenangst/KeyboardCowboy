import Configuration
import Foundation
import Testing

@Test func `explicit keyboard chord allows ordered focus cycles but not mixed effects`() throws {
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
  guard case let .steps(steps) = workflow.executionSupport else {
    Issue.record("Expected an ordered, runnable focus workflow")
    return
  }

  #expect(steps.compactMap { step -> String? in
    guard case let .windowFocus(_, metadata) = step else { return nil }

    return metadata.id
  } == ["stack-command", "previous-in-stack-command"])

  file.configurations[0].groups[0].workflows[0].commands[1] = other
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.activationReview().runnableWorkflows.contains { $0.id == workflow.id })
}

@Test func `saved window fill supports one enabled command without enabling triggers`() throws {
  let url = windowFocusFixtureURL.deletingLastPathComponent().appending(path: "SavedWindowFillWorkflow.json")
  let document = try ConfigurationReader.load(from: url)
  var file = try #require(document.file)
  var workflow = file.configurations[0].groups[0].workflows[0]
  guard case let .steps(steps) = workflow.executionSupport, steps.count == 1,
        case let .windowTiling(command) = steps[0]
  else {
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

@Test func `orders all supported steps skips disabled rows and rejects an enabled unsupported tail`() throws {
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
  try workflow.commands.insert(unknownRow(enabled: false), at: 0)
  guard case let .steps(steps) = workflow.executionSupport, steps.count == 3,
        case let .windowTiling(fill) = steps[0],
        case let .keyboardSequence(keys) = steps[1],
        case let .windowTiling(repeatFill) = steps[2]
  else {
    Issue.record("Expected the three supported commands in saved order")
    return
  }

  #expect(fill.kind == .fill)
  #expect([fill.meta.id, keys.meta.id, repeatFill.meta.id] == ["first-fill", "fixed-keys", "repeat-fill"])
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["fill-then-keys", "window-center"])

  try workflow.commands.append(unknownRow(enabled: true))
  guard case .unsupported = workflow.executionSupport else {
    Issue.record("Expected an unsupported tail to reject the entire workflow")
    return
  }
}

@Test func `legacy window fill imports with approval required and preserves payload`() async throws {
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
  guard case let .steps(steps) = workflow.executionSupport, steps.count == 1,
        case let .windowTiling(command) = steps[0], command.kind == .fill
  else {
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
    writerSource.replacingOccurrences(
      of: #"{"id":"first","name":"Before"}"#,
      with: #"""
      {"id":"first","name":"Fill","commands":[{"windowTilingCommand":{"kind":"fill","meta":{"id":"fill",\#
      "name":"Fill","enabled":true}}}]}
      """#,
    )
    .utf8,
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

@Test func `saved dismiss notification is manual only`() throws {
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
        case let .dismissNotification(metadata)? = steps.first
  else {
    Issue.record("Expected a saved dismiss-notification system step")
    return
  }

  #expect(metadata.id == "dismiss-step")
  var file = try #require(ConfigurationReader.load(from: windowFocusFixtureURL).file)
  file.configurations[0].groups[0].workflows = [workflow]
  #expect(file.keyboardActivations().isEmpty)
}

@Test func `explicit fn chord runs one foreground app open but not lifecycle or app activation`() throws {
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
  let payload = try #require(try String(data: JSONEncoder().encode(command), encoding: .utf8))
  let step = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data("""
  {"id":"close-step","name":"Close","content":{"application":{"_0":\(payload)}}}
  """.utf8))
  workflow.commands = [step]
  file.configurations[0].groups[0].workflows = [workflow]
  #expect(file.keyboardActivations().isEmpty)
}

@Test func `explicit keyboard sequence is manual and does not activate legacy payloads`() async throws {
  let url = windowFocusFixtureURL.deletingLastPathComponent().appending(path: "SavedKeyboardSequenceWorkflow.json")
  let document = try ConfigurationReader.load(from: url)
  var file = try #require(document.file)
  guard case let .steps(steps) = file.configurations[0].groups[0].workflows[0].executionSupport, steps.count == 1,
        case let .keyboardSequence(sequence) = steps[0]
  else {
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
