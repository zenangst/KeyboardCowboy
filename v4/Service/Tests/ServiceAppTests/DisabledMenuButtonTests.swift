@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import ServiceApp
import ServiceIPC
import Testing

private let menuButtonSource = #"""
[{"id":"c","name":"C","groups":[{"id":"g","name":"G","workflows":[
{"id":"mixed","name":"Mixed","execution":"serial",
"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"k","modifiers":["r@"]}]}},
"commands":[
{"menuBarCommand":{"meta":{"id":"old","enabled":false,"name":"","delay":250},
"tokens":[{"menuItem":{"name":"File"}},{"menuItem":{"name":"Old"}}]}},
{"uiElementCommand":{"meta":{"id":"ax","enabled":false,"name":"Button"},"predicates":[
{"id":"predicate","kind":"button","compare":{"equals":{}},"properties":["description"],"value":"e\u0301 "}]}},
{"menuBarCommand":{"meta":{"id":"new","enabled":true,"name":""},
"tokens":[{"menuItem":{"name":"File"}},{"menuItem":{"name":"Fixture only"}}]}},
{"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"printf 'test'\n"}},
"meta":{"id":"shell","enabled":true,"name":"Shell","notification":"capsule"}}}]}]}]}]
"""#

extension MixedScriptTests {
  @Test(arguments: [
    (#""ax","enabled":false"#, #""ax","enabled":true"#),
    (#""shell","enabled":true"#, #""shell","enabled":false"#),
    (#""serial""#, #""concurrent""#),
    (#""equals":{}"#, #""equals":{},"future":true"#),
  ])
  func `ambiguous menu script variants stay withheld`(_ from: String, _ to: String) async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(menuButtonSource.replacingOccurrences(of: from, with: to).utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let plan = try ConfigurationWriter.NativePublication(importing: draft, layout: .current())
    let group = try #require(plan.document.file?.configurations.first?.groups.first)
    #expect(group.workflows.isEmpty && group.shortcutReservations?.map(\.id) == ["mixed"])
    #expect(plan.report.workflows.first?.blockingCommandIDs == ["ax"])
  }

  @Test func `fresh disabled button preserves menu then shell and requires approval before dispatch`() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let url = home.appending(path: "legacy.json")
    try Data(menuButtonSource.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let plan = try ConfigurationWriter.NativePublication(importing: draft, layout: .current())
    let file = try #require(plan.document.file)
    let workflow = try #require(file.configurations[0].groups[0].workflows.first)
    #expect(file.requiresActivationReview && !workflow.hasExplicitActivation)
    #expect(workflow.commands.map(\.isEnabled) == [false, false, true, true])
    let match = try #require(workflow.commands[1].editableUIElementButton)
    #expect(match.predicateID == "predicate" && match.value.utf8.elementsEqual("e\u{301} ".utf8))
    let support = workflow.executionSupport
    #expect(!support.supportsKeyboardActivation && !workflow.hasOnlyRepeatableCommands)
    #expect(support.literalInlineShellCommandIDsRequiringApproval == ["shell"])
    guard case let .steps(steps) = support, steps.count == 2, case let .menuBar(menu) = steps[0],
          case let .literalInlineShell(script, owner, id) = steps[1] else {
      Issue.record("Wrong plan")
      return
    }

    #expect(menu.meta.id == "new" && owner == "mixed" && id == "shell")
    #expect(script.source == .inline("printf 'test'\n"))
    try await assertManualAdmissionThenShellApproval(plan.document, at: location)
  }

  private func assertManualAdmissionThenShellApproval(
    _ pending: ConfigurationDocument, at location: ConfigurationLocation,
  ) async throws {
    try pending.source.write(to: location.url, options: .withoutOverwriting)
    let activation = try await ConfigurationWriter.prepareActivationApproval(in: pending)
    try ConfigurationWriter.save(activation, at: location)
    let active = try ConfigurationReader.load(from: location.url)
    let app = RepeatTestApplication()
    var dispatched = [String]()
    let runner = ServiceRunner(
      frontmostApplication: { app }, hasAccessibility: { true },
      makeScriptDispatcher: { .init(routes: Self.fakeRoutes()) },
      recordAction: { dispatched.append($0.diagnosticName) },
      openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(active, at: location.url)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("mixed", cliLocation: location)
    }
    #expect(dispatched.isEmpty)

    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "mixed")
    let review = try await ConfigurationWriter.prepareManualInvocationOptIn(in: active, workflow: address)
    try ConfigurationWriter.save(review, at: location)
    let reviewed = try ConfigurationReader.load(from: location.url)
    runner.loadConfiguration(reviewed, at: location.url)
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("mixed", cliLocation: location)
    }
    #expect(dispatched.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: InlineShellApproval.manualApprovalURL(at: location).path))
    #expect(!FileManager.default.fileExists(atPath: InlineShellApproval.keyboardApprovalURL(at: location).path))
  }
}
