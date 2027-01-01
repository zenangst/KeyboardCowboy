import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import os
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct OfflineExecutionDependencyTests {
  enum Scenario: CaseIterable {
    case valid, invalidResult, failedProducer, hostDenied, hostRevoked, unsupportedSibling, callerCancelled
  }

  @Test(arguments: Scenario.allCases, [false, true])
  func `saved workflow preflights siblings and checks dependent output`(scenario: Scenario, native: Bool) async throws {
    let document = try await document(scenario: scenario, native: native)
    let trace = OSAllocatedUnfairLock(initialState: [String]())
    let consent = OSAllocatedUnfairLock(initialState: scenario != .hostDenied)
    let runner = ServiceRunner(
      frontmostApplication: { nil }, hasAccessibility: { false }, canPost: { false },
      appleScriptConsent: { consent.withLock { $0 } },
      makeScriptDispatcher: {
        makeDispatcher { _, _ in
          trace.withLock { $0.append("producer") }
          if scenario == .hostRevoked { consent.withLock { $0 = false } }
          if scenario == .failedProducer { throw CocoaError(.coderInvalidValue) }
          if scenario == .callerCancelled { try await Task.sleep(for: .seconds(5)) }
          return scenario == .invalidResult ? "malformed\0result" : "literal%20value"
        }
      },
      openSavedDestination: { url, bundle in
        #expect(bundle == nil)
        trace.withLock { $0.append(url.absoluteString) }
        return true
      },
      openEditor: { Issue.record("Unexpected editor route") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    switch scenario {
    case .valid:
      #expect(try await runner.run("parent") == .succeeded)
      #expect(trace.withLock { $0 } == ["producer", "https://example.invalid/literal%20value"])
    case .invalidResult, .failedProducer:
      await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run("parent") }
      #expect(trace.withLock { $0 } == ["producer"])
    case .hostDenied, .hostRevoked:
      await #expect(throws: ServiceIPC.Failure.appleScriptHostApprovalRequired) { try await runner.run("parent") }
      #expect(trace.withLock { $0 } == (scenario == .hostDenied ? [] : ["producer"]))
    case .unsupportedSibling:
      let expected: ServiceIPC.Failure = native ? .workflowNotFound : .unsupportedWorkflow
      await #expect(throws: expected) { try await runner.run("parent") }
      #expect(trace.withLock { $0 }.isEmpty)
    case .callerCancelled:
      try await cancelAfterProducerStarts(runner, trace: trace)
    }
  }

  private func cancelAfterProducerStarts(
    _ runner: ServiceRunner, trace: OSAllocatedUnfairLock<[String]>,
  ) async throws {
    let task = Task { try await runner.run("parent") }
    defer { task.cancel() }
    let deadline = ContinuousClock.now + .seconds(2)
    while trace.withLock({ $0.isEmpty }), ContinuousClock.now < deadline { await Task.yield() }
    try #require(trace.withLock { $0 } == ["producer"])
    task.cancel()
    await #expect(throws: ServiceIPC.Failure.runCancelled) { try await task.value }
    #expect(trace.withLock { $0 } == ["producer"])
  }

  private func document(scenario: Scenario, native: Bool) async throws -> ConfigurationDocument {
    let producer = Command.Script(
      kind: .appleScript(variant: .regular), source: .inline("inert fixture"),
      meta: .init(id: "produce", variableName: "result"),
    )
    let child = ConfigurationDocument.Workflow(id: "child", name: "Child", isEnabled: true, commands: [
      .init(id: producer.id, name: "Producer", isEnabled: true, kind: "scriptCommand", content: .script(producer)),
    ])
    let parent = ConfigurationDocument.Workflow(id: "parent", name: "Parent", isEnabled: true, commands: [
      .init(id: "child-call", name: "Call", isEnabled: true, kind: "runWorkflow",
            content: .runWorkflow(.init(workflowID: child.id, meta: .init(id: "child-call")))),
      .init(id: "disabled", name: "Disabled", isEnabled: false, kind: "openCommand", content: .open(.init(
        path: "https://example.invalid/must-not-open", meta: .init(id: "disabled", isEnabled: false),
      ))),
      .init(id: "use", name: "Use", isEnabled: true, kind: "openCommand",
            content: .open(.init(path: "https://example.invalid/$result", meta: .init(id: "use")))),
    ] + (scenario == .unsupportedSibling ? [
      .init(id: "unsupported", name: "Unsupported", isEnabled: true, kind: nil, content: .unsupported),
    ] : []))
    let group = ConfigurationDocument.Group(
      id: "g", name: "Group", symbol: "", color: "", isEnabled: true, workflows: [parent, child],
    )
    let file = ConfigurationFile(configurations: [.init(id: "c", name: "", groups: [group])],
                                 requiresActivationReview: false)
    let bytes = try file.encoded()
    guard native else { return try ConfigurationReader.parse(bytes) }

    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try bytes.write(to: url)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let pending = try await ConfigurationWriter.NativePublication(upgrading: url, layout: layout).document
    return try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  }
}

extension OfflineExecutionDependencyTests {
  enum Handoff: CaseIterable {
    case success, invalidCount, failedCopy, revokedReceipt, postingRevoked
  }

  @Test(arguments: Handoff.allCases, [false, true])
  func `reviewed Copy handoff never reaches the consumer on failure`(scenario: Handoff, native: Bool) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    defer { try? FileManager.default.removeItem(at: home) }
    let app = RepeatTestApplication()
    let bundle = try #require(app.bundleIdentifier)
    let document = try await handoffDocument(home: home, bundle: bundle, native: native)
    try document.source.write(to: location.url)
    let review = try #require(InlineShellApproval.keyboardReview(
      in: document, at: location, workflow: .init(configurationID: "c", groupID: "g", workflowID: "w"),
      commandID: "start",
    ))
    try InlineShellApproval.approve(review, at: location)
    let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["w"])
    let trace = OSAllocatedUnfairLock(initialState: [String]())
    var canPost = true
    let runner = ServiceRunner(
      frontmostApplication: { app }, hasAccessibility: { true }, canPost: { canPost },
      makeScriptDispatcher: {
        var routes = MixedScriptTests.fakeRoutes()
        routes.reviewedShellFile = { args in
          #expect(args.count == 2 && args.first == "/fixture/tool")
          trace.withLock { $0.append(args.last ?? "") }
          return scenario == .invalidCount ? "invalid" : "42"
        }
        return .init(routes: routes)
      },
      secureInput: { false },
      postKeyboardSequence: { sequence, _, target in
        #expect(target === app && sequence.layoutPlayback?.keys.first?.label == "c")
        trace.withLock { $0.append("copy") }
        if scenario == .revokedReceipt { try InlineShellApproval.revoke(receipt, at: location) }
        if scenario == .postingRevoked { canPost = false }
        return scenario != .failedCopy
      },
      openEditor: { Issue.record("Unexpected editor route") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    let result = try? await runner.run(
      "w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      keyboardShell: (location, receipt), matchedApplication: app,
    )
    #expect(result == (scenario == .success ? .succeeded : nil))
    let expected: [String] = switch scenario {
    case .success: ["count", "copy", "42"]
    case .invalidCount: ["count"]
    default: ["count", "copy"]
    }
    #expect(trace.withLock { $0 } == expected)
  }

  private func handoffDocument(home: URL, bundle: String, native: Bool) async throws -> ConfigurationDocument {
    let legacy = home.appending(path: "legacy.json")
    let data = Data(#"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},
    "workflows":[{"id":"w","name":"Selection","execution":"serial","commands":[
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"/fixture/tool count"}},
    "meta":{"id":"start","enabled":true,"name":"Count","variableName":"BEFORE"}}},
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"c","modifiers":["@"]}]}}},
    "meta":{"id":"copy","name":"Copy","enabled":true,"delay":10}}},
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"/fixture/tool $BEFORE"}},
    "meta":{"id":"finish","enabled":true,"name":"Finish"}}}],
    "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"g","modifiers":["r@"]}]}}}]}]}]
    """#.utf8)
    try data.write(to: legacy)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    var pending = draft.document
    if native {
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      pending = try ConfigurationWriter.NativePublication(importing: draft, layout: layout).document
    }
    return try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  }
}
