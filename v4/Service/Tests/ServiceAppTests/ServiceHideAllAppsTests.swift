import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor @Test(arguments: [false, true])
func `hide all passes only the current workflow's enabled applications in order`(nested: Bool) async throws {
  func app(
    _ id: String, _ action: Command.Application.Action, enabled: Bool = true, metadataEnabled: Bool = true,
  ) -> ConfigurationDocument.CommandRow {
    var command = Command.Application(
      id: id, action: action,
      application: .init(bundleIdentifier: "fixture.\(id)", bundleName: id, path: "/Fixture/\(id).app"),
    )
    command.meta.isEnabled = metadataEnabled
    return .init(id: id, name: id, isEnabled: enabled, kind: "applicationCommand", content: .application(command))
  }
  let group = ConfigurationDocument.Group(
    id: "g", name: "G", symbol: "", color: "", isEnabled: true, workflows: [
      .init(id: "parent", name: "Parent", isEnabled: true, commands: [app("parent", .open)]),
      .init(id: "child", name: "Child", isEnabled: true, commands: [
        app("first", .open), app("excluded", .open, enabled: false), app("second", .unhide), app("target", .hide),
        app("disabled-target", .unhide, metadataEnabled: false),
      ]),
    ],
  )
  let file = ConfigurationFile(
    configurations: [.init(id: "c", name: "C", groups: [group])], requiresActivationReview: false,
  )
  var received: [[String]] = []
  let runner = ServiceRunner(runSavedSystemAction: { action, commands in
    #expect(action == .hideAllApps)
    #expect(commands.map(\.action) == [.open, .unhide, .hide])
    received.append(commands.map(\.application.bundleIdentifier))
    return .invoked
  }, openEditor: { Issue.record("Unexpected editor launch") })
  defer { runner.stop() }
  runner.loadConfiguration(try ConfigurationReader.parse(file.encoded()))
  let saved = try ServiceRunner.SavedRun(
    session: #require(runner.workflowSession), revision: runner.configurationRevision,
  )
  // Exercise the internal transport without enabling import or executing any application commands.
  typealias Step = WorkflowRuntime.Step<ServiceRunner.Action>
  let hide = Step(metadata: .init(id: "hide"), payload: .savedSystem(.hideAllApps))
  let child = Step(metadata: .init(id: "call"), payload: .runWorkflow("child", steps: [hide]))
  let id = nested ? "parent" : "child"
  let steps = nested ? [child] : [hide]
  await #expect(throws: ServiceIPC.Failure.self) {
    try await runner.execute(steps, id: id, lane: .serial)
  }
  #expect(received.isEmpty)
  _ = try await runner.execute(steps, id: id, lane: .serial, savedRun: saved)
  #expect(received == [["fixture.first", "fixture.second", "fixture.target"]])
  runner.configurationRevision += 1
  await #expect(throws: ServiceIPC.Failure.staleConfiguration) {
    try await runner.execute(steps, id: id, lane: .serial, savedRun: saved)
  }
  #expect(received.count == 1)
}
