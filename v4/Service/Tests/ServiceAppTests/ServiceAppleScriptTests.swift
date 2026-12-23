@testable import Configuration
import Foundation
import ScriptingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

private let workflowID = "applescript-output-to-text"

private func appleScriptFixture(_ name: String) -> URL {
  URL(filePath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../../Scripts/Fixtures/\(name)AppleScriptOutputWorkflow.json")
    .standardizedFileURL
}

func makeDispatcher(
  _ inline: @escaping @Sendable (String, String) async throws -> String?,
) -> ScriptCommandDispatcher {
  ScriptCommandDispatcher(routes: .init(
    appleScriptInline: inline,
    appleScriptFile: { _, _ in Issue.record("Unexpected AppleScript file route"); return nil },
    jxaInline: { _ in Issue.record("Unexpected JXA route"); return nil },
    shellInline: { _ in Issue.record("Unexpected inline shell route"); return nil },
    shellFile: { _ in Issue.record("Unexpected shell file route"); return nil },
    clearAppleScriptCache: { Issue.record("Unexpected cache clear") },
  ))
}

@MainActor
@Test(arguments: ["Saved", "Legacy"])
func `saved apple script output reaches later text step`(format: String) async throws {
  let document: ConfigurationDocument
  if format == "Legacy" {
    let source = try ConfigurationReader.load(from: appleScriptFixture(format))
    #expect(source.file == nil)
    document = try await ConfigurationWriter.prepareLegacyImport(from: appleScriptFixture(format)).document
  } else {
    document = try ConfigurationReader.load(from: appleScriptFixture(format))
  }

  let runner = ServiceRunner(makeScriptDispatcher: {
    Issue.record("Unapproved workflow attempted to run a script")
    return makeDispatcher { _, _ in nil }
  }, openEditor: { Issue.record("Unexpected editor launch") })
  runner.loadConfiguration(document)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
    try await runner.run(workflowID)
  }

  let approved = try await ConfigurationWriter.prepareActivationApproval(in: document).document
  let file = try #require(approved.file)
  let workflow = try #require(file.configurations.first?.groups.first?.workflows.first)
  guard case let .steps(steps) = file.executionSupport(for: workflow), steps.count == 2,
        case let .appleScript(script) = steps[0], case let .text(text) = steps[1]
  else {
    Issue.record("Expected a saved inline AppleScript followed by Text")
    return
  }

  if format == "Legacy" {
    #expect(script.meta.delay == 125)
    #expect(script.meta.notification == .capsule)
    let row = try #require(workflow.commands.first)
    #expect(row.legacyPayload == nil && row.editableInlineAppleScript?.command == script)
    #expect(row.originalInlineAppleScript == nil && script.meta.variableName == "result")
  }

  let request = WorkflowRuntime.Request(
    workflowID: workflow.id, origin: .manual,
    steps: [.init(metadata: script.meta, payload: steps[0]), .init(metadata: text.meta, payload: steps[1])],
  )
  try await verifyScriptOutput(request)
}

@MainActor private func verifyScriptOutput(
  _ request: WorkflowRuntime.Request<ConfigurationDocument.Workflow.ExecutionStep>,
) async throws {
  let dispatcher = makeDispatcher { source, id in
    #expect(source == #"return "$literal""#)
    #expect(id == "script")
    return "\n🧪 $literal\n"
  }
  let executor = WorkflowRuntime.Executor<ConfigurationDocument.Workflow.ExecutionStep, String>(sleep: { delay in
    #expect(delay == .milliseconds(125))
  }, dispatch: { step, _, context in
    switch step.payload {
    case let .appleScript(script):
      let output = try await ServiceWorkflowValues.runAppleScript(script, using: dispatcher)
      return .init(snapshot: context.snapshot, output: output)
    case let .text(text):
      let text = try ServiceWorkflowValues.resolve(text, variables: context.variables)
      return .init(snapshot: text.input, output: "")
    default:
      Issue.record("Unexpected execution step")
      return .init(snapshot: context.snapshot, output: "")
    }
  })
  let result = try await executor.run(request, from: .init(snapshot: "", variables: ["literal": "unexpected"]))
  #expect(result.context.snapshot == "[\n🧪 $literal\n]")
}

@MainActor
@Test(arguments: [nil, ServiceIPC.Failure.workflowFailed, .runCancelled])
func `saved apple script in manual service runner`(expectedFailure: ServiceIPC.Failure?) async throws {
  let document = try ConfigurationReader.load(from: appleScriptFixture("Saved"))
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: document).document
  let scriptOnly = try await ConfigurationWriter.prepareEdit(in: approved) { file in
    file.configurations[0].groups[0].workflows[0].commands.removeLast()
    file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 12, modifiers: [.control])
    file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  }.document
  let file = try #require(scriptOnly.file)
  #expect(file.activationReview().runnableWorkflows.map(\.id) == [workflowID])
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.applicationActivation() == nil)

  var dispatches = 0
  let runner = ServiceRunner(makeScriptDispatcher: {
    dispatches += 1
    return makeDispatcher { _, _ in
      if expectedFailure == .runCancelled {
        withUnsafeCurrentTask { $0?.cancel() }
        return "discarded"
      }
      if let expectedFailure { throw expectedFailure }
      return nil
    }
  }, openEditor: { Issue.record("Unexpected editor launch") })
  runner.loadConfiguration(scriptOnly)
  let automaticOrigins: [WorkflowRuntime.Origin] = [
    .keyboardTrigger(processIdentifier: 1),
    .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
  ]
  for origin in automaticOrigins {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run(workflowID, origin: origin)
    }
  }
  #expect(dispatches == 0)
  if let expectedFailure {
    await #expect(throws: expectedFailure) {
      try await runner.run(workflowID)
    }
  } else {
    #expect(try await runner.run(workflowID) == .succeeded)
  }
  #expect(dispatches == 1)
}

@Test func `previously imported opaque apple script requires reimport`() async throws {
  let document = try ConfigurationReader.load(from: appleScriptFixture("Saved"))
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: document).document
  let opaque = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(#"""
  {
    "id": "script", "name": "AppleScript result", "kind": "scriptCommand", "content": {"unsupported": {}},
    "legacyPayload": "{\"scriptCommand\":{\"kind\":\"scpt\",\"source\":{\"inline\":{\"_0\":\"return 1\"}},\#
  \"meta\":{\"id\":\"script\",\"name\":\"AppleScript result\",\"enabled\":true}}}"
  }
  """#.utf8))
  let oldImport = try await ConfigurationWriter.prepareEdit(in: approved) { file in
    file.configurations[0].groups[0].workflows[0].commands[0] = opaque
  }.document
  let file = try #require(oldImport.file)
  #expect(!file.requiresActivationReview)
  #expect(file.activationReview().runnableWorkflows.isEmpty)
}

@MainActor
struct SavedCommandNotificationTests {
  @Test func `retained unknown notification cannot become a notification-free command`() async throws {
    let source = try ConfigurationReader.load(from: appleScriptFixture("Saved"))
    let document = try await ConfigurationWriter.prepareEdit(in: source) { file in
      var workflow = file.configurations[0].groups[0].workflows[0]
      workflow.commands.removeLast()
      workflow.commands[0].legacyPayload = LegacyJSON(#"{"scriptCommand":{"meta":{"notification":"future"}}}"#)
      file.configurations[0].groups[0].workflows[0] = workflow
    }.document
    #expect(document.file?.activationReview().runnableWorkflows.isEmpty == true)
  }

  @Test(arguments: ["capsule", "bezel", "commandPanel", "unknown"])
  func `known notification styles enter individual shell review`(option: String) async throws {
    let payload = #"""
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"fixture"}},
      "meta":{"id":"step","name":"Shell","enabled":true,"notification":"\#(option)"}}}
    """#
    let source = #"""
    [{"id":"config","name":"Fixture","groups":[{"id":"group","name":"Fixture","workflows":[
      {"id":"shell","name":"Shell","commands":[\#(payload)]}
    ]}]}]
    """#
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let url = home.appending(path: "legacy.json")
    try Data(source.utf8).write(to: url)
    let preview = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let document = try ConfigurationWriter.saveImport(preview, at: location, approveAll: true)
    let row = try #require(document.configurations.first?.groups.first?.workflows.first?.commands.first)
    #expect((row.editableLiteralInlineShell != nil) == (option != "unknown"))
    #expect((row.inlineShellRevision != nil) == (option != "unknown"))
    #expect(row.legacyPayload?.source == (option == "unknown" ? payload : nil))
    let opaque = ConfigurationDocument.CommandRow(
      id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
      content: .unsupported, legacyPayload: .init(payload),
    )
    #expect((opaque.editableLiteralInlineShell != nil) == (option != "unknown"))
    if let archived = opaque.editableLiteralInlineShell {
      let address = ConfigurationWriter.WorkflowAddress(
        configurationID: "config", groupID: "group", workflowID: "shell",
      )
      let restored = try await ConfigurationWriter.prepareEdit(in: document) { file in
        file.configurations[0].groups[0].workflows[0].commands[0] = opaque
        try file.setLiteralInlineShellSource(archived.source, commandID: row.id, at: address)
      }.document
      let restoredRow = try #require(restored.configurations.first?.groups.first?.workflows.first?.commands.first)
      #expect(restoredRow.editableLiteralInlineShell?.command == archived.command)
      #expect(row.nativeShell?.meta == archived.command.meta && row.nativeShell?.source == archived.command.source)
      #expect(restoredRow.inlineShellRevision != nil && restoredRow.inlineShellRevision != row.inlineShellRevision)
    }
    if option == "unknown" {
      await verifyUnapprovedShell(document, at: location, expecting: .activationReviewRequired)
      let reviewed = try await ConfigurationWriter.prepareActivationApproval(in: document).document
      await verifyUnapprovedShell(reviewed, at: location, expecting: .unsupportedWorkflow)
    } else {
      await verifyUnapprovedShell(document, at: location, expecting: .inlineShellApprovalRequired)
    }
  }

  private func verifyUnapprovedShell(
    _ document: ConfigurationDocument, at location: ConfigurationLocation, expecting failure: ServiceIPC.Failure,
  ) async {
    let runner = ServiceRunner(
      presentNotification: { _, _ in Issue.record("Unexpected presentation"); return false },
      makeScriptDispatcher: {
        Issue.record("Unapproved shell reached dispatch")
        return makeDispatcher { _, _ in nil }
      },
      openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    await #expect(throws: failure) {
      try await runner.run("shell", cliLocation: location)
    }
  }

  @Test(arguments: ["quick", "slow", "failure", "cancel", "website", "bezel", "commandPanel"])
  func `ordinary saved command dispatches the retained notification`(scenario: String) async throws {
    let approved = try await approvedScript(scenario: scenario)
    var events: [SavedCommandNotification.Event] = []
    var effects = 0
    let runner = ServiceRunner(
      presentNotification: { _, event in events.append(event); return true },
      makeScriptDispatcher: {
        effects += 1
        return makeDispatcher { _, _ in
          if scenario == "slow" { try await Task.sleep(for: .milliseconds(750)) }
          if scenario == "cancel" { throw CancellationError() }
          if scenario == "failure" { throw CocoaError(.coderInvalidValue) }
          return "\nfixture\n"
        }
      }, openSavedDestination: { _, _ in
        effects += 1
        return true
      },
      openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    switch scenario {
    case "cancel":
      await #expect(throws: ServiceIPC.Failure.runCancelled) { try await runner.run(workflowID) }
      #expect(events.isEmpty && effects == 1)
    case "failure":
      await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run(workflowID) }
      #expect(events == [.failure(CocoaError(.coderInvalidValue).localizedDescription)])
    default:
      #expect(try await runner.run(workflowID) == .succeeded)
      let expected: [SavedCommandNotification.Event] = switch scenario {
      case "bezel", "commandPanel": [.success("AppleScript result fixture")]
      case "quick": [.success("\nfixture\n")]
      case "website": [.success("https://example.invalid/")]
      default: [.running, .success("AppleScript result fixture")]
      }
      #expect(effects == 1 && events == expected)
    }
  }

  private func approvedScript(
    scenario: String,
  ) async throws -> ConfigurationDocument {
    let url = appleScriptFixture("Legacy")
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    let document = try await ConfigurationWriter.prepareEdit(in: imported) { file in
      var workflow = file.configurations[0].groups[0].workflows[0]
      workflow.commands.removeLast()
      let row = workflow.commands[0]
      guard case var .script(script) = row.content else { throw CocoaError(.coderInvalidValue) }

      script.meta.delay = nil
      if scenario != "quick" { script.meta.variableName = nil }
      if scenario == "bezel" { script.meta.notification = .bezel }
      if scenario == "commandPanel" { script.meta.notification = .commandPanel }
      workflow.commands[0] = .init(
        id: row.id,
        name: row.name,
        isEnabled: true,
        kind: nil,
        content: scenario == "website"
          ? .open(.init(path: "https://example.invalid/", meta: .init(id: row.id, name: "", notification: .capsule))) :
          .script(script),
      )
      file.configurations[0].groups[0].workflows[0] = workflow
    }.document
    return try await ConfigurationWriter.prepareActivationApproval(in: document).document
  }
}

@Test(arguments: [
  (#"{"shellScript":{}}"#, "inline", "return 1"),
  (#"{"appleScript":{"variant":{"jxa":{}}}}"#, "inline", "return 1"),
  (#"{"appleScript":{"variant":{"jxa":{}}}}"#, "path", "/tmp/fixture.scpt"),
  (#"{"appleScript":{"variant":{"regular":{}}}}"#, "path", "/tmp/fixture.scpt"),
  (#"{"appleScript":{"variant":{"regular":{}}}}"#, "inline", " "),
])
func `saved scripts outside inline AppleScript cannot run without review`(
  kind: String, source: String, value: String,
) throws {
  let fixture = try String(contentsOf: appleScriptFixture("Saved"), encoding: .utf8)
    .replacingOccurrences(of: #"{ "appleScript": { "variant": { "regular": {} } } }"#, with: kind)
    .replacingOccurrences(of: #"{ "inline": { "_0": "return \"$literal\"" } }"#, with: """
    {"\(source)":{"_0":"\(value)"}}
    """)
  let document = try ConfigurationReader.parse(Data(fixture.utf8))
  let file = try #require(document.file)
  #expect(file.activationReview().runnableWorkflows.isEmpty)
  if source == "path" {
    let workflow = try #require(file.configurations.first?.groups.first?.workflows.first)
    let command = try #require(workflow.commands.first)
    guard case let .script(script) = command.content, case let .path(path) = script.source else {
      Issue.record("Expected the archived file-backed AppleScript source")
      return
    }

    #expect(path == value)
    #expect(command.editableInlineAppleScript == nil)
    let support = file.executionSupport(for: workflow)
    if script.kind == .appleScript(variant: .regular) {
      #expect(support.editorRunBlocker == .requiresExternalContext)
      #expect(support.literalInlineShellCommandIDsRequiringApproval == [command.id])
      #expect(!support.supportsKeyboardActivation)
    } else {
      #expect(support.editorRunBlocker == .unsupported)
    }
  }
}
