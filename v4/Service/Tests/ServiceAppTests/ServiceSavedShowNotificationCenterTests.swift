import AppleScriptRuntime
import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

private let showCenterFixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .appending(path: "../../../Scripts/Fixtures/LegacyShowNotificationCenter.json")
  .standardizedFileURL

@MainActor
@Test(arguments: ["missing", "invoked", "denied"])
func `dismiss distinguishes missing target invocation and failure`(_ scenario: String) async throws {
  var calls = 0
  let runner = ServiceRunner(hasAccessibility: { true }, runSavedSystemAction: { action in
    #expect(action == .dismissNotification)
    calls += 1
    if scenario == "denied" { throw CocoaError(.fileReadNoPermission) }
    return scenario == "missing" ? .noDismissibleNotification : .invoked
  }, openEditor: { Issue.record("Unexpected editor launch") })
  defer { runner.stop() }
  if scenario == "denied" {
    await #expect(throws: ServiceIPC.Failure.commandFailed) {
      try await runner.run(.dismissNotification, argument: nil, includeOutput: false)
    }
  } else {
    let result = try await runner.run(.dismissNotification, argument: nil, includeOutput: false)
    #expect(result.outcome == (scenario == "missing" ? .noOp : .succeeded))
  }
  #expect(calls == 1)
}

@MainActor
@Test(arguments: [false, true], [false, true])
func `open notification dispatches once and reports a missing banner as noOp`(
  visible: Bool,
  details: Bool,
) async throws {
  var calls = 0
  let runner = ServiceRunner(hasAccessibility: { true }, runSavedSystemAction: { action in
    #expect(action == (details ? .openNotificationDetails : .openNotification))
    calls += 1
    return visible ? .invoked : .noOpenableNotification
  }, openEditor: { Issue.record("Unexpected editor launch") })
  defer { runner.stop() }
  let result = try await runner.run(
    details ? .openNotificationDetails : .openNotification,
    argument: nil,
    includeOutput: false,
  )
  #expect(result.outcome == (visible ? .succeeded : .noOp))
  #expect(calls == 1)
}

@Test(arguments: [false, true])
@MainActor
func `saved Show Notification Center runs manually after approval and propagates Automation denial`(
  denied: Bool,
) async throws {
  var dispatched = 0
  let runner = ServiceRunner(makeScriptDispatcher: {
    dispatched += 1
    return makeDispatcher { source, id in
      #expect(id == "showNotificationCenter")
      #expect(source.contains("AXToggleUI"))
      if denied {
        let denial = NSError(domain: NSOSStatusErrorDomain, code: -1743)
        throw AppleScriptRuntime.NSAppleScript.Error.unableToExecute(denial)
      }
      return nil
    }
  }, openEditor: { Issue.record("Unexpected editor launch") })
  defer { runner.stop() }

  let pending = try await ConfigurationWriter.prepareLegacyImport(from: showCenterFixture).document
  runner.loadConfiguration(pending)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("show-center") }

  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  try verifyShowCenterImport(approved)
  runner.loadConfiguration(approved)
  let blocked = ServiceRunner(openEditor: {})
  defer { blocked.stop() }
  blocked.loadConfiguration(approved)
  await #expect(throws: ServiceIPC.Failure.appleScriptHostApprovalRequired) { try await blocked.run("show-center") }
  let automaticOrigins: [WorkflowRuntime.Origin] = [
    .keyboardTrigger(processIdentifier: 1),
    .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
  ]
  for origin in automaticOrigins {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("show-center", origin: origin)
    }
  }
  #expect(dispatched == 0)

  if denied {
    await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run("show-center") }
  } else {
    #expect(try await runner.run("show-center") == .succeeded)
  }
  #expect(dispatched == 1)
}

private func verifyShowCenterImport(_ approved: ConfigurationDocument) throws {
  let file = try #require(approved.file)
  let workflow = try file.workflowForRun("show-center")
  let support = file.executionSupport(for: workflow)
  guard case let .steps(steps) = support, steps.count == 1,
        case let .showNotificationCenter(metadata) = steps.first
  else {
    Issue.record("Expected a saved Show Notification Center step")
    return
  }

  let row = try #require(workflow.commands.first)
  #expect(row.kind == "systemCommand")
  #expect(row.legacyPayload?.source ==
    #"""
    {"systemCommand":{"kind":"showNotificationCenter","meta":{"id":"show-center-step","name":"Toggle Notifications",\#
    "enabled":true,"delay":1,"variableName":"centerName"}}}
    """#)
  #expect(metadata.id == row.id && metadata.name == "Toggle Notifications" && metadata.isEnabled)
  #expect(metadata.delay == 1 && metadata.variableName == "centerName")
  #expect(!workflow.hasOnlyRepeatableCommands)
  #expect(!support.supportsKeyboardActivation)
  #expect(support.editorRunBlocker == .requiresExternalContext)
}
