import AppKit
import Configuration
import Foundation
import os
import ScriptingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
struct MixedScriptTests {
  @Test func `mixed inline shells require individual approvals before any command runs and preserve order`() async throws {
    let fixture = try await Fixture()
    let recorder = Recorder()
    let documentAvailable = OSAllocatedUnfairLock(initialState: false)
    let value = "/tmp/a b;$(printf injected)"
    let runner = ServiceRunner(
      frontmostApplication: { NSRunningApplication.current },
      hasAccessibility: { true },
      makeScriptDispatcher: {
        var routes = Self.fakeRoutes()
        routes.contextShell = { source, environment in
          #expect(source == Fixture.firstSource && environment == ["FILEPATH": value])
          recorder.record("first shell")
          return nil
        }
        routes.shellInline = { source in
          #expect(source == Fixture.secondSource)
          recorder.record("second shell")
          return nil
        }
        return .init(routes: routes)
      },
      captureContext: { references, _ in
        #expect(references == [.filePath])
        return documentAvailable.withLock { $0 } ? ["FILEPATH": value, "PASTEBOARD": "unrelated"] : [:]
      },
      openSavedDestination: { url, _ in
        #expect(url.absoluteString == Fixture.destination)
        recorder.record("open")
        return true
      },
      openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)

    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("mixed", cliLocation: fixture.location)
    }
    #expect(recorder.effects.isEmpty)

    try InlineShellApproval.approve(fixture.review(commandID: "first"), at: fixture.location)
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("mixed", cliLocation: fixture.location)
    }
    #expect(recorder.effects.isEmpty)

    try InlineShellApproval.approve(fixture.review(commandID: "second"), at: fixture.location)
    #expect(try await runner.run("mixed", cliLocation: fixture.location) == .noOp)
    #expect(recorder.effects.isEmpty)
    documentAvailable.withLock { $0 = true }
    #expect(try await runner.run("mixed", cliLocation: fixture.location) == .succeeded)
    #expect(recorder.effects == ["first shell", "open", "second shell"])

    try InlineShellApproval.revoke(fixture.review(commandID: "second"), at: fixture.location)
    recorder.clear()
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("mixed", cliLocation: fixture.location)
    }
    #expect(recorder.effects.isEmpty)
  }

  @Test func `compiled AppleScript dispatch is manual and pinned to reviewed bytes`() async throws {
    let fixture = try await Fixture()
    let file = fixture.home.appending(path: "fixture.scpt")
    let bytes = Data("FasdUAS fixture".utf8)
    try bytes.write(to: file)
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "compiled")
    let token = try #require(InlineShellApproval.review(in: fixture.document, at: fixture.location, workflow: address, commandID: "file"))
    #expect(InlineShellApproval.keyboardReview(in: fixture.document, at: fixture.location, workflow: address, commandID: "file") == nil)
    var calls = 0
    let runner = ServiceRunner(makeScriptDispatcher: {
      var routes = Self.fakeRoutes()
      routes.reviewedAppleScriptFile = { snapshot in
        #expect(snapshot.bytes == bytes)
        calls += 1
        return nil
      }
      return .init(routes: routes)
    }, openEditor: { Issue.record("Unexpected editor") })
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("compiled", cliLocation: fixture.location)
    }
    try InlineShellApproval.approve(token, at: fixture.location)
    #expect(try await runner.run("compiled", cliLocation: fixture.location) == .succeeded)
    try Data("FasdUAS replacement".utf8).write(to: file, options: .atomic)
    #expect(InlineShellApproval.approvedSource(for: token, at: fixture.location) == nil)
    #expect(throws: InlineShellApproval.Failure.self) { try InlineShellApproval.approve(token, at: fixture.location) }
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("compiled", cliLocation: fixture.location)
    }
    #expect(calls == 1)
  }

  private static func fakeRoutes() -> ScriptCommandDispatcher.Routes {
    .init(
      appleScriptInline: { _, _ in Issue.record("Unexpected inline script"); return nil },
      appleScriptFile: { _, _ in Issue.record("Reopened script path"); return nil },
      jxaInline: { _ in Issue.record("Unexpected JXA"); return nil },
      shellInline: { _ in Issue.record("Unexpected shell"); return nil },
      shellFile: { _ in Issue.record("Unexpected file"); return nil }, clearAppleScriptCache: {},
    )
  }

  private struct Recorder: Sendable {
    private let recorded = OSAllocatedUnfairLock(initialState: [String]())
    var effects: [String] { recorded.withLock { $0 } }
    func record(_ effect: String) { recorded.withLock { $0.append(effect) } }
    func clear() { recorded.withLock { $0.removeAll() } }
  }

  private final class Fixture {
    static let firstSource = #"printf '%s' "$FILEPATH""#
    static let secondSource = "printf second"
    static let destination = "https://example.invalid/mixed"

    let home: URL
    let location: ConfigurationLocation
    let document: ConfigurationDocument

    init() async throws {
      let path = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
      defer { free(path) }
      home = URL(filePath: String(cString: path)).appending(path: UUID().uuidString)
      location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
      let legacy = home.appending(path: "v3.json")
      let first = try Self.script(id: "first", source: Self.firstSource)
      let open = #"{"openCommand":{"path":"\#(Self.destination)","meta":{"id":"open","name":"Open","enabled":true}}}"#
      let second = try Self.script(id: "second", source: Self.secondSource)
      try Data(#"""
      [{"id":"config","name":"Fixture","groups":[{"id":"group","name":"Mixed","workflows":[
        {"id":"mixed","name":"Mixed","commands":[\#(first),\#(open),\#(second)]},
        {"id":"compiled","name":"Compiled","commands":[{"scriptCommand":{"kind":{"appleScript":{"variant":{"regular":{}}}},"source":{"path":{"_0":"\#(home.path)/fixture.scpt"}},"meta":{"id":"file","enabled":true,"name":"Fixture"}}}]}
      ]}]}]
      """#.utf8).write(to: legacy)

      let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
      let imported = try ConfigurationWriter.saveImport(preview, at: location, approveAll: true)
      document = imported
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func review(commandID: String) throws -> InlineShellApproval.Review {
      try #require(InlineShellApproval.review(
        in: document, at: location,
        workflow: .init(configurationID: "config", groupID: "group", workflowID: "mixed"),
        commandID: commandID,
      ))
    }

    private static func script(id: String, source: String) throws -> String {
      let encodedSource = try String(decoding: JSONEncoder().encode(["inline": ["_0": source]]), as: UTF8.self)
      return #"{"scriptCommand":{"kind":"sh","source":\#(encodedSource),"meta":{"id":"\#(id)","name":"Shell","enabled":true}}}"#
    }
  }
}
