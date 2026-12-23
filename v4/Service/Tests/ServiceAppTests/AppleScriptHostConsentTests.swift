import Commands
import Foundation
import ScriptingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
@Test func `execution host consent is explicit versioned and independently revocable`() throws {
  let domain = "AppleScriptHostTests.\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: domain))
  defer { defaults.removePersistentDomain(forName: domain) }
  defaults.set(true, forKey: "workflowsEnabled")
  defaults.set("previous", forKey: "approvedAppleScriptHost")
  func load() -> ServicePreferences { ServicePreferences(defaults: defaults, domain: domain) }
  let preferences = load()
  #expect(!preferences.appleScriptHostApproved)
  preferences.setAppleScriptHostApproved(true)
  #expect(load().appleScriptHostApproved)
  preferences.setAppleScriptHostApproved(false)
  #expect(!load().appleScriptHostApproved)
  #expect(load().workflowsEnabled)
  #expect(!ServiceRunner(appleScriptConsent: { true }, openEditor: {}).appleScriptAllowed())
}

@MainActor
@Test func `host consent blocks a nested workflow before earlier effects`() async {
  let script = Command.Script(
    kind: .appleScript(variant: .regular), source: .inline("return 17"), meta: .init(id: "script", name: "Script"),
  )
  var effects = 0
  let runner = ServiceRunner(
    appleScriptConsent: { false },
    makeScriptDispatcher: { makeDispatcher { _, _ in nil } },
    recordAction: { _ in effects += 1 },
    openEditor: {},
  )
  defer { runner.stop() }
  let steps: [WorkflowRuntime.Step<ServiceRunner.Action>] = [
    .init(metadata: .init(id: "first", name: "First"), payload: .activateLastApplication),
    .init(metadata: .init(id: "child", name: "Child"), payload: .runWorkflow("child", steps: [
      .init(metadata: script.meta, payload: .appleScript(script)),
    ])),
  ]
  await #expect(throws: ServiceIPC.Failure.appleScriptHostApprovalRequired) {
    try await runner.execute(steps, id: "test", lane: .serial)
  }
  #expect(effects == 0)
}

@MainActor
@Test func `system actions cannot enter the legacy Bring All to Front fallback`() async {
  let windows = ServiceWindowCommands()
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await windows.runSystem(.activateLastApplication, workflowApplications: [])
  }
}

@MainActor
@Test(arguments: [true, false], [true, false])
func `revoked host or unconfirmed script cannot continue the workflow`(revoke: Bool, builtIn: Bool) async throws {
  let domain = "AppleScriptHostTests.\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: domain))
  defer { defaults.removePersistentDomain(forName: domain) }
  let preferences = ServicePreferences(defaults: defaults, domain: domain)
  preferences.setAppleScriptHostApproved(true)
  let script = Command.Script(
    kind: .appleScript(variant: .regular), source: .inline("return 17"), meta: .init(id: "script", name: "Script"),
  )
  var calls = 0
  let runner = ServiceRunner(
    appleScriptConsent: { preferences.appleScriptHostApproved },
    makeScriptDispatcher: {
      calls += 1
      return makeDispatcher { _, _ in
        guard revoke else { throw AppleScript.XPC.Failure.unconfirmed }

        await preferences.setAppleScriptHostApproved(false)
        return "late"
      }
    },
    openSavedDestination: { _, _ in Issue.record("Stale workflow tail"); return false },
    openEditor: {},
  )
  defer { runner.stop() }
  let url = try #require(URL(string: "https://example.invalid/"))
  let steps: [WorkflowRuntime.Step<ServiceRunner.Action>] = [
    .init(metadata: script.meta, payload: builtIn ? .savedSystem(.showNotificationCenter) : .appleScript(script)),
    .init(metadata: .init(id: "tail", name: "Tail"), payload: .openDestination(url, applicationBundleID: nil)),
  ]
  await #expect(throws: revoke ? ServiceIPC.Failure.appleScriptHostApprovalRequired : .workflowOutcomeUnknown) {
    try await runner.execute(steps, id: "test", lane: .serial)
  }
  #expect(calls == 1)
}
