import AppKit
import Configuration
import Foundation
import ScriptingFeature
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct ManualCompiledAppleScriptTests {
  @Test func `manual compiled AppleScript preflights permission file grant and host consent`() async throws {
    let fixture = try await Fixture()
    let probe = Probe(fixture: fixture)
    let runner = ServiceRunner(
      frontmostApplication: { NSRunningApplication.current },
      hasAccessibility: { probe.accessibility },
      appleScriptConsent: { probe.hostConsent },
      makeScriptDispatcher: { probe.dispatcher() },
      captureContext: { _, _ in ["CURRENT_WORKING_DIRECTORY": "/fixture"] },
      secureInput: { false },
      openSavedDestination: { url, bundle in
        #expect(url.path == "/fixture" && bundle == nil)
        probe.effects.record("open")
        return true
      },
      openEditor: { Issue.record("Unexpected editor") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)

    let review = try fixture.review()
    #expect(review.compiledAppleScript?.bytes == fixture.bytes)
    try await expectBlocked(runner, probe, .inlineShellApprovalRequired)
    try InlineShellApproval.approve(review, at: fixture.location)

    try await expectBlocked(runner, probe, .accessibilityRequired)
    probe.accessibility = true
    probe.hostConsent = false
    try await expectBlocked(runner, probe, .appleScriptHostApprovalRequired)
    probe.hostConsent = true
    try Data("FasdUAS changed".utf8).write(to: fixture.scriptURL, options: .atomic)
    try await expectBlocked(runner, probe, .inlineShellApprovalRequired)
    #expect(probe.scriptCalls == 0)

    try fixture.bytes.write(to: fixture.scriptURL, options: .atomic)
    try InlineShellApproval.approve(fixture.review(), at: fixture.location)
    #expect(try await runner.run("composed", cliLocation: fixture.location) == .succeeded)
    #expect(probe.effects.effects == ["open", "script"])
    #expect(probe.scriptCalls == 1)

    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run(
        "composed",
        origin: .keyboardTrigger(processIdentifier: NSRunningApplication.current.processIdentifier),
      )
    }
  }

  private func expectBlocked(
    _ runner: ServiceRunner,
    _ probe: Probe,
    _ failure: ServiceIPC.Failure,
  ) async throws {
    await #expect(throws: failure) { try await runner.run("composed", cliLocation: probe.fixture.location) }
    #expect(probe.effects.effects.isEmpty)
  }

  @MainActor private final class Probe {
    let fixture: Fixture
    let effects = MixedScriptTests.Recorder()
    var accessibility = false
    var hostConsent = true
    var scriptCalls = 0

    init(fixture: Fixture) { self.fixture = fixture }

    func dispatcher() -> ScriptCommandDispatcher {
      var routes = MixedScriptTests.fakeRoutes()
      routes.reviewedAppleScriptFile = { [self] snapshot in
        #expect(snapshot.bytes == fixture.bytes)
        scriptCalls += 1
        effects.record("script")
        return nil
      }
      return .init(routes: routes)
    }
  }

  private final class Fixture {
    let home: URL
    let location: ConfigurationLocation
    let document: ConfigurationDocument
    let bytes = Data("FasdUAS inert fixture".utf8)
    let address = ConfigurationWriter.WorkflowAddress(
      configurationID: "config", groupID: "group", workflowID: "composed",
    )
    var scriptURL: URL { home.appending(path: "fixture.scpt") }

    @MainActor init() async throws {
      let temporary = FileManager.default.temporaryDirectory
      let resolved = try #require(realpath(temporary.path, nil))
      defer { free(resolved) }
      home = URL(filePath: String(cString: resolved)).appending(path: UUID().uuidString)
      location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
      let source = home.appending(path: "v3.json")
      let json = #"""
      [{"id":"config","name":"Fixture","groups":[{"id":"group","name":"Group","workflows":[
        {"id":"composed","name":"Composed","execution":"serial","commands":[
          {"openCommand":{"path":"$CURRENT_WORKING_DIRECTORY","meta":{"id":"open","name":"Open","enabled":true}}},
          {"scriptCommand":{"kind":{"appleScript":{"variant":{"regular":{}}}},
            "source":{"path":{"_0":"\#(home.appending(path: "fixture.scpt").path)"}},
            "meta":{"id":"script","name":"Fixture","enabled":true}}}
        ]}
      ]}]}]
      """#
      try Data(json.utf8).write(to: source)
      let pending = try await ConfigurationWriter.prepareLegacyImport(from: source)
      document = try ConfigurationWriter.saveImport(pending, at: location, approveAll: true)
      try bytes.write(to: scriptURL)
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func review() throws -> InlineShellApproval.Review {
      try #require(InlineShellApproval.review(
        in: document, at: location, workflow: address, commandID: "script",
      ))
    }
  }
}
