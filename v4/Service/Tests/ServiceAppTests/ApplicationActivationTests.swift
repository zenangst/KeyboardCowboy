import AppKit
import ApplicationTriggers
import Combine
import Commands
import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
@Test func applicationActivationWithoutDocumentHasNoRule() {
  #expect(ApplicationActivation.rule(in: nil) == nil)
}

@MainActor
@Test func applicationActivationPendingReviewHasNoRule() throws {
  let document = try applicationActivationDocument(requiresActivationReview: true)
  #expect(ApplicationActivation.rule(in: document) == nil)
}

@MainActor
@Test func applicationActivationApprovedRouteHasOnlyFrontMostContext() throws {
  let document = try applicationActivationDocument(requiresActivationReview: false)
  let rule = try #require(ApplicationActivation.rule(in: document))

  #expect(rule.workflowID == "window-stack")
  #expect(rule.bundleIdentifier == "com.example.fixture")
  #expect(rule.contexts == [.frontMost])
}

@MainActor
@Test(arguments: [Command.WindowFocus.Kind.moveFocusToNextWindow, .moveFocusToPreviousWindow])
func `saved stage focus rejects nonmanual runs`(_ kind: Command.WindowFocus.Kind) async throws {
  var file = try #require(applicationActivationDocument(requiresActivationReview: false).file)
  try file.setWindowFocus(at: .init(configurationID: "fixture", groupID: "focus", workflowID: "window-stack"),
                          commandID: "stack-command", kind: kind)
  file.requiresActivationReview = false
  let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
  defer { runner.stop() }
  try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
  let origins: [WorkflowRuntime.Origin] = [
    .keyboardTrigger(processIdentifier: -1),
    .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
  ]
  for origin in origins {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("window-stack", origin: origin) }
  }
}

@MainActor
@Test func `approved companion launches on app events without startup replay or repeat launch`() async throws {
  let foreground = try #require(NSWorkspace.shared.runningApplications.first {
    $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != "com.apple.calculator"
  })
  let triggerID = try #require(foreground.bundleIdentifier)
  let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let json = #"""
  [{"id":"config","name":"Test","userModes":[{"id":"mode","name":"Mode","isEnabled":true}],"groups":[{"id":"group","name":"Test","workflows":[
    {"id":"companion","name":"Companion","trigger":{"application":[{"id":"trigger","contexts":["frontMost","launched"],"application":{"bundleIdentifier":"\#(triggerID)","bundleName":"Fixture","path":"/Fixture.app"}}]},"commands":[
      {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.calculator","bundleName":"Calculator","displayName":"Calculator","path":"/System/Applications/Calculator.app"},"meta":{"id":"open","name":"Open","enabled":true},"modifiers":["background","hidden","onlyIfNotRunning"]}},
      {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.example.off","bundleName":"Off","displayName":"Off","path":"/Off.app"},"meta":{"id":"off","name":"Off","enabled":false},"modifiers":["background","hidden","onlyIfNotRunning"]}}
    ]}
  ]}]}]
  """#
  try Data(json.utf8).write(to: file, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: file) }
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: file)
  #expect(ApplicationActivation.rule(in: draft.document) == nil)
  var native = try #require(draft.document.file)
  var workflow = native.configurations[0].groups[0].workflows[0]
  #expect(workflow.applicationCompanionActivation?.bundleIdentifier == triggerID)
  #expect(workflow.applicationActivationBundleID == nil)
  workflow.trigger = nil
  for index in workflow.commands.indices { workflow.commands[index].legacyPayload = nil }
  native.configurations[0].groups[0].workflows[0] = workflow
  let withoutArchive = try ConfigurationReader.parse(JSONEncoder().encode(native))
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: withoutArchive).document
  #expect(ApplicationActivation.rule(in: approved)?.contexts == [.launched, .frontMost])

  var receive: (@MainActor (ApplicationTriggers.Change) -> Void)?
  var currentForeground: NSRunningApplication?
  let activation = ApplicationActivation(source: .init(
    snapshot: { .init(runningBundleIdentifiers: [triggerID], frontmostBundleIdentifier: nil) },
    observe: { receive = $0; return AnyCancellable {} },
  ), frontmost: { currentForeground?.bundleIdentifier })
  defer { activation.stop() }
  var launches: [Command.Application] = []
  var alreadyRunning = false
  let runner = ServiceRunner(frontmostApplication: { currentForeground }, openSavedApplication: { command in
    if alreadyRunning, command.modifiers.contains(.onlyIfNotRunning) { return false }

    launches.append(command)
    alreadyRunning = true
    return true
  }, openEditor: { Issue.record("Unexpected editor launch") })
  defer { runner.stop() }
  runner.loadConfiguration(approved)
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run("companion", origin: .applicationTrigger(bundleIdentifier: triggerID, context: "closed"))
  }
  var outcomes: [ServiceIPC.RunOutcome] = []
  activation.replace(from: approved) { match in
    do {
      try await outcomes.append(runner.run(
        match.workflowID, origin: .applicationTrigger(bundleIdentifier: match.bundleIdentifier, context: match.context.rawValue),
      ))
    } catch { Issue.record(error) }
  }
  let emit = try #require(receive)
  emit(.runningApplications([triggerID]))
  #expect(outcomes.isEmpty)
  emit(.runningApplications([]))
  emit(.runningApplications([triggerID]))
  func awaitOutcomes(_ count: Int) async {
    let deadline = ContinuousClock.now + .seconds(1)
    while outcomes.count < count, ContinuousClock.now < deadline { await Task.yield() }
  }
  await awaitOutcomes(1)
  #expect(outcomes == [.succeeded])
  #expect(launches.first?.application.bundleIdentifier == "com.apple.calculator")
  #expect(launches.first?.modifiers == [.background, .hidden, .onlyIfNotRunning])

  currentForeground = foreground
  emit(.frontmostApplication(triggerID))
  await awaitOutcomes(2)
  #expect(outcomes == [.succeeded, .noOp])
  #expect(launches.count == 1)
}

private func applicationActivationDocument(requiresActivationReview: Bool) throws -> ConfigurationDocument {
  let fixture = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "Scripts/Fixtures/SavedWindowFocusWorkflow.json")
  var file = try #require(ConfigurationReader.load(from: fixture).file)
  file.requiresActivationReview = requiresActivationReview
  file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  return try ConfigurationReader.parse(JSONEncoder().encode(file))
}
