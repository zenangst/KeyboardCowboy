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
@Test func `application activation without document has no rule`() {
  #expect(ApplicationActivation.rule(in: nil) == nil)
}

@MainActor
@Test func `application activation pending review has no rule`() throws {
  let document = try applicationActivationDocument(requiresActivationReview: true)
  #expect(ApplicationActivation.rule(in: document) == nil)
}

@MainActor
@Test func `application activation approved route has only front most context`() throws {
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
  try file.setWindowFocus(
    at: .init(configurationID: "fixture", groupID: "focus", workflowID: "window-stack"),
    commandID: "stack-command",
    kind: kind,
  )
  file.requiresActivationReview = false
  let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
  defer { runner.stop() }
  try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
  let origins: [WorkflowRuntime.Origin] = [
    .keyboardTrigger(processIdentifier: -1),
    .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
  ]
  for origin in origins {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("window-stack", origin: origin)
    }
  }
}

@MainActor
@Test func `overlapping application matches are dropped and stale focus is not redirected`() async throws {
  let document = try applicationActivationDocument(requiresActivationReview: false)
  let bundle = "com.example.fixture"
  let original = RepeatTestApplication()
  original.bundle = bundle
  var current = original
  var checks = 0
  var receive: (@MainActor (ApplicationTriggers.Change) -> Void)?
  let activation = ApplicationActivation(source: .init(
    snapshot: { .init(runningBundleIdentifiers: [bundle], frontmostBundleIdentifier: nil) },
    observe: { receive = $0; return AnyCancellable {} },
  ), frontmost: { checks += 1; return current })
  defer { activation.stop() }
  var runs = 0
  activation.replace(from: document) { _, _ in runs += 1 }
  let emit = try #require(receive)
  emit(.frontmostApplication(bundle))
  emit(.frontmostApplication(nil))
  emit(.frontmostApplication(bundle))
  current = RepeatTestApplication()
  current.bundle = bundle
  let deadline = ContinuousClock.now + .seconds(1)
  while checks < 2, ContinuousClock.now < deadline { await Task.yield() }
  try #require(checks == 2)
  #expect(runs == 0)
  current = original
  for _ in 0 ..< 2 {
    emit(.frontmostApplication(nil))
    emit(.frontmostApplication(bundle))
  }
  while runs == 0, ContinuousClock.now < deadline { await Task.yield() }
  #expect(runs == 1)
  #expect(checks == 4)
}

private final class LaunchingApplication: NSRunningApplication, @unchecked Sendable {
  var didExit = false
  override var isTerminated: Bool { didExit }
  override var bundleIdentifier: String? { "com.example.launcher" }
  override var processIdentifier: pid_t { 42 }
  override var launchDate: Date? { .distantPast }
  override func isEqual(_ object: Any?) -> Bool { self === object as AnyObject? }
}

@MainActor
@Test(arguments: [
  "stable", "terminated", "replaced", "replacedBeforeEffect",
  "replacedBeforeDelivery", "ambiguousAtObservation", "missingIdentity",
])
func `approved companion rejects stale launches without startup replay or repeat launch`(
  _ scenario: String,
) async throws {
  let foreground = LaunchingApplication()
  let triggerID = try #require(foreground.bundleIdentifier)
  let file = try makeApplicationActivationFile(triggerID: triggerID)
  defer { try? FileManager.default.removeItem(at: file) }
  let approved = try await makeApplicationActivationApproved(triggerID: triggerID, file: file)
  let fixture = CompanionLaunch(scenario: scenario, foreground: foreground, triggerID: triggerID)
  try await fixture.run(approved)
}

@MainActor private final class CompanionLaunch {
  let scenario: String
  let foreground: LaunchingApplication
  let triggerID: String
  var running: LaunchingApplication
  var receive: (@MainActor (ApplicationTriggers.Change) -> Void)?
  var currentForeground: NSRunningApplication?
  var lookups = 0
  var launches: [Command.Application] = []
  var alreadyRunning = false
  var outcomes: [ServiceIPC.RunOutcome] = []
  var dispatches = 0
  init(scenario: String, foreground: LaunchingApplication, triggerID: String) {
    self.scenario = scenario
    self.foreground = foreground
    self.triggerID = triggerID
    running = foreground
  }

  func run(_ approved: ConfigurationDocument) async throws {
    let activation = ApplicationActivation(source: .init(
      snapshot: { [self] in .init(runningBundleIdentifiers: [triggerID], frontmostBundleIdentifier: nil) },
      observe: { [self] handler in receive = handler; return AnyCancellable {} },
    ), frontmost: { [self] in currentForeground }, running: { [self] bundle in
      #expect(bundle == triggerID)
      lookups += 1
      return [running]
    })
    defer { activation.stop() }
    let runner = ServiceRunner(frontmostApplication: { [self] in currentForeground },
                               openSavedApplication: { [self] command in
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
    activation.replace(from: approved) { [self] match, isCurrent in
      dispatches += 1
      if scenario == "replacedBeforeEffect" { running = LaunchingApplication() }
      do {
        try await outcomes.append(runner.run(
          match.workflowID, origin: .applicationTrigger(
            bundleIdentifier: match.bundleIdentifier,
            context: match.context.rawValue,
          ),
          activationIsCurrent: isCurrent,
        ))
      } catch { Issue.record(error) }
    }
    try await verifyDelivery()
  }

  private func verifyDelivery() async throws {
    let emit = try #require(receive)
    emit(.runningApplications([triggerID]))
    #expect(outcomes.isEmpty)
    emit(.runningApplications([]))
    let observed = ApplicationTriggers.Change.observedRunningApplications([foreground])
    emitObservation(emit, observed: observed)
    try verifyObservationLookup(emit)
    if scenario == "terminated" || scenario == "replaced" {
      if scenario == "terminated" { foreground.didExit = true } else { running = LaunchingApplication() }
      let deadline = ContinuousClock.now + .seconds(1)
      while lookups < 2, ContinuousClock.now < deadline { await Task.yield() }
      #expect(lookups == 2)
      #expect(dispatches == 0)
      #expect(launches.isEmpty)
      return
    }
    func awaitOutcomes(_ count: Int) async {
      let deadline = ContinuousClock.now + .seconds(1)
      while outcomes.count < count, ContinuousClock.now < deadline { await Task.yield() }
    }
    await awaitOutcomes(1)
    if scenario == "replacedBeforeEffect" {
      #expect(outcomes == [.noOp])
      #expect(launches.isEmpty)
      return
    }
    #expect(outcomes == [.succeeded])
    #expect(dispatches == 1)
    #expect(launches.first?.application.bundleIdentifier == "com.apple.calculator")
    #expect(launches.first?.modifiers == [.background, .hidden, .onlyIfNotRunning])

    currentForeground = foreground
    emit(.frontmostApplication(triggerID))
    await awaitOutcomes(2)
    #expect(outcomes == [.succeeded, .noOp])
    #expect(launches.count == 1)
  }

  private func verifyObservationLookup(_ emit: @MainActor (ApplicationTriggers.Change) -> Void) throws {
    if ["replacedBeforeDelivery", "ambiguousAtObservation", "missingIdentity"].contains(scenario) {
      // A rejected observation must not occupy the pending slot, even for one actor turn.
      let before = lookups
      emit(.runningApplications([]))
      emit(.observedRunningApplications([running]))
      try #require(lookups == before + 1)
    } else {
      try #require(lookups == 1)
    }
  }

  private func emitObservation(
    _ emit: @MainActor (ApplicationTriggers.Change) -> Void, observed: ApplicationTriggers.Change,
  ) {
    switch scenario {
    case "replacedBeforeDelivery":
      running = LaunchingApplication()
      emit(observed)
    case "ambiguousAtObservation":
      emit(.observedRunningApplications([foreground, LaunchingApplication()]))
    case "missingIdentity":
      emit(.runningApplications([triggerID]))
    default:
      emit(observed)
    }
  }
}

@MainActor private func makeApplicationActivationFile(
  triggerID: String,
) throws -> URL {
  let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let json = #"""
  [{"id":"config","name":"Test","userModes":[{"id":"mode","name":"Mode","isEnabled":true}],"groups":[{"id":"group",\#
  "name":"Test","workflows":[
    {"id":"companion","name":"Companion","trigger":{"application":[{"id":"trigger","contexts":["frontMost",\#
  "launched"],"application":{"bundleIdentifier":"\#(triggerID)","bundleName":"Fixture","path":"/Fixture.app"}}]},\#
  "commands":[
      {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.calculator",\#
  "bundleName":"Calculator","displayName":"Calculator","path":"/System/Applications/Calculator.app"},\#
  "meta":{"id":"open","name":"Open","enabled":true},"modifiers":["background","hidden","onlyIfNotRunning"]}},
      {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.example.off","bundleName":"Off",\#
  "displayName":"Off","path":"/Off.app"},"meta":{"id":"off","name":"Off","enabled":false},"modifiers":["background",\#
  "hidden","onlyIfNotRunning"]}}
    ]}
  ]}]}]
  """#
  try Data(json.utf8).write(to: file, options: .withoutOverwriting)
  return file
}

@MainActor private func makeApplicationActivationApproved(
  triggerID: String,
  file: URL,
) async throws -> ConfigurationDocument {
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
  return approved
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
