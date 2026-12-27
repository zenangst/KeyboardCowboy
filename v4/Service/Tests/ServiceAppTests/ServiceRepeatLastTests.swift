import AppKit
import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing

final class RepeatTestApplication: NSRunningApplication, @unchecked Sendable {
  var bundle = "com.example.Source"
  override var processIdentifier: pid_t { 42 }
  override var bundleIdentifier: String? { bundle }
  override var launchDate: Date? { .distantPast }
  override var isTerminated: Bool { false }
  override func isEqual(_ object: Any?) -> Bool { self === object as AnyObject? }
}

@MainActor
struct ServiceRepeatLastTests {
  private enum TestFailure: Error { case stopped }

  @Test func `imported Repeat Last Workflow keeps the scheduled destination rather than resolving a chord`(
  ) async throws {
    let document = try await ConfigurationWriter.prepareEdit(in: snapshot()) { file in
      for (index, name) in ["first", "second"].enumerated() {
        let app = Command.Application(id: name, application: .init(
          bundleIdentifier: "org.example.\(name)", bundleName: name, path: "/Fixtures/\(name).app",
        ))
        file.configurations[0].groups[0].workflows[index + 1].commands = [
          .init(id: name, name: name, isEnabled: true, kind: "applicationCommand", content: .application(app)),
        ]
      }
    }.document
    var opened: [String] = []
    let app = RepeatTestApplication()
    var inventory = ModeLaunchHost.native()
    inventory.registrations = { id in
      guard let name = ["first", "second"].first(where: { id == "org.example.\($0)" }) else { return [] }

      return ModeLaunchHost.installedFixture(id, path: "/Fixtures/\(name).app").registrations(id)
    }
    inventory.running = { _ in [] }
    let runner = ServiceRunner(frontmostApplication: { app }, modeHost: inventory, openSavedApplication: { command in
      opened.append(command.application.path)
      return true
    }, openEditor: { Issue.record("Unexpected editor launch") })
    defer { runner.stop() }
    try await runner.loadConfiguration(ConfigurationWriter.prepareActivationApproval(in: document).document)
    let pid = app.processIdentifier
    #expect(try await runner.run("open") == .succeeded)
    #expect(try await runner.run("repeat", origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
    #expect(try await runner.run("last-app") == .succeeded)
    #expect(try await runner.run("repeat", origin: .keyboardTrigger(processIdentifier: -1)) == .noOp)
    #expect(try await runner.run("repeat", origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
    #expect(opened == ["/Fixtures/first.app", "/Fixtures/first.app", "/Fixtures/second.app", "/Fixtures/second.app"])
  }

  private func snapshot() async throws -> ConfigurationDocument {
    let fixture = URL(filePath: #filePath)
      .deletingLastPathComponent()
      .appending(path: "../../../Scripts/Fixtures/LegacyRepeatLastWorkflow.json")
      .standardizedFileURL
    let pending = try await ConfigurationWriter.prepareLegacyImport(from: fixture).document
    let row = try #require(pending.configurations[0].groups[0].workflows[0].commands.first)
    #expect(row.kind == "repeatLastWorkflow" && row.legacyPayload == nil)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    return try await ConfigurationWriter.prepareEdit(in: approved) { file in
      file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 1, modifiers: [.control])
    }.document
  }

  @Test(arguments: [nil, ServiceIPC.Failure.workflowFailed, .runCancelled])
  func `scheduled targets survive success error and cancellation`(failure: ServiceIPC.Failure?) async throws {
    var opens = 0
    let runner = ServiceRunner(captureContext: { references, _ in
      #expect(references == [.pasteboard])
      return ["PASTEBOARD": Bundle.main.bundleURL.path]
    }, openEditor: {
      opens += 1
      if opens == 1, let failure {
        if failure == .runCancelled {
          withUnsafeCurrentTask { $0?.cancel() }
          try Task.checkCancellation()
        }
        throw TestFailure.stopped
      }
    })
    try await runner.loadConfiguration(snapshot())
    #expect(try await runner.run("repeat") == .noOp)
    if let failure {
      await #expect(throws: failure) { try await runner.run("open") }
    } else {
      #expect(try await runner.run("open") == .succeeded)
    }
    #expect(try await runner.run("repeat") == .succeeded)
    #expect(try await runner.run("repeat") == .succeeded)
    #expect(opens == 3)
  }

  @Test func `repeat starts with fresh context and rejects manual-only targets on a chord`() async throws {
    var captures = 0
    var opens = 0
    let runner = ServiceRunner(captureContext: { _, _ in
      captures += 1
      return captures == 2 ? [:] : ["PASTEBOARD": Bundle.main.bundleURL.path]
    }, openEditor: { opens += 1 })
    let document = try await snapshot()
    runner.loadConfiguration(document)
    #expect(try await runner.run("open") == .succeeded)
    await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run("repeat") }
    #expect(opens == 1)
    #expect(try await runner.run("repeat") == .succeeded)
    #expect(opens == 2)

    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("repeat", origin: .keyboardTrigger(processIdentifier: -1))
    }
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run(
        "repeat",
        origin: .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
      )
    }
    // This action schedules but has no predecessor because the history monitor was not started.
    #expect(try await runner.run("last-app") == .noOp)
    #expect(try await runner.run("repeat") == .noOp)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("repeat", origin: .keyboardTrigger(processIdentifier: -1))
    }
    #expect(opens == 2)
  }

  @Test func `direct and application trigger runs do not record`() async throws {
    let runner = ServiceRunner(captureContext: { _, _ in ["PASTEBOARD": Bundle.main.bundleURL.path] }, openEditor: {})
    try await runner.loadConfiguration(snapshot())
    #expect(try await runner.run(.openFile, argument: Bundle.main.bundleURL.path, includeOutput: false)
      .outcome == .succeeded)
    #expect(try await runner.run("repeat") == .noOp)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run(
        "open",
        origin: .applicationTrigger(bundleIdentifier: "com.example.repeat-last-test", context: "activated"),
      )
    }
    #expect(try await runner.run("repeat") == .noOp)
  }

  @Test func `pausing saved workflows preserves commands and discovery and clears repeat history`() async throws {
    let path = Bundle.main.bundleURL.path
    var opens = 0
    let runner = ServiceRunner(captureContext: { _, _ in ["PASTEBOARD": path] }, openEditor: { opens += 1 })
    let document = try await snapshot()
    runner.loadConfiguration(document)
    #expect(try await runner.run("open") == .succeeded)

    let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "kc-\(UUID().uuidString.prefix(12))")
    let endpoint = ServiceIPC.Endpoint(directory: directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let workflows = ServiceIPC.WorkflowList(workflows: [
      .init(configurationID: "fixture", groupID: "manual", id: "open", name: "Open Pasteboard Path", isEnabled: true),
    ], isStale: false)
    let server = try ServiceIPC.Server(
      at: endpoint, workflowList: { workflows },
      runWorkflow: { id async throws(ServiceIPC.Failure) in try await runner.run(id) },
      runCommand: { id, argument, app, output async throws(ServiceIPC.Failure) in
        try await runner.run(id, argument: argument, applicationBundleID: app, includeOutput: output)
      }, status: { .init(serviceVersion: "test", configuration: .loaded, hasSnapshot: true) },
    )
    defer { server.stop() }

    runner.setWorkflowsEnabled(false)
    await #expect(throws: ServiceIPC.Failure.workflowsPaused) {
      try await runner.run("repeat")
    }
    await #expect(throws: ServiceIPC.Failure.workflowsPaused) {
      try await runner.run("open", origin: .keyboardTrigger(processIdentifier: -1))
    }
    await #expect(throws: ServiceIPC.Failure.workflowsPaused) {
      try await runner.run(
        "open",
        origin: .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
      )
    }
    try await Task.detached { () throws in
      #expect(try ServiceIPC.runWorkflow("open", at: endpoint).error == .workflowsPaused)
      #expect(try ServiceIPC.workflowList(at: endpoint).workflowList == workflows)
      #expect(try ServiceIPC.status(at: endpoint).status?.configuration == .loaded)
      #expect(try ServiceIPC.commandList(at: endpoint).commandList?.contains("open.file") == true)
      #expect(try ServiceIPC.runCommand("open.file", argument: path, at: endpoint).commandRun == .succeeded)
    }
    .value
    #expect(runner.configuration?.source == document.source)
    #expect(opens == 2)

    runner.setWorkflowsEnabled(true)
    #expect(try await runner.run("repeat") == .noOp)
    #expect(try await runner.run("open") == .succeeded)
    #expect(try await runner.run("repeat") == .succeeded)
    #expect(opens == 4)
  }
}

extension ServiceRepeatLastTests {
  @Test func `selection captured after a focus switch cannot schedule or replace history`() async throws {
    let document = try await ConfigurationWriter.prepareEdit(in: snapshot()) { file in
      let open = Command.Open(path: "$SELECTED_TEXT", meta: .init(id: "open"))
      file.configurations[0].groups[0].workflows[1].commands = [
        .init(id: "open", name: "Open", isEnabled: true, kind: nil, content: .open(open)),
      ]
    }.document
    var app = RepeatTestApplication()
    var effects = 0
    let runner = ServiceRunner(frontmostApplication: { app }, captureContext: { references, _ in
      #expect(references == [.selectedText])
      await Task.yield()
      app = RepeatTestApplication()
      return ["SELECTED_TEXT": "https://example.invalid/"]
    }, openSavedDestination: { _, _ in
      effects += 1
      return true
    }, openEditor: { Issue.record("Unexpected editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(document)
    #expect(try await runner.run("open") == .noOp)
    #expect(try await runner.run("repeat") == .noOp)
    #expect(effects == 0)
  }

  @Test(arguments: ["cancel", "reload", "pause"])
  func `late context cannot revive an interrupted repeat`(_ fault: String) async throws {
    try await checkInterruptedContext(snapshot(), repeatID: "repeat", fault: fault)
  }

  func checkInterruptedContext(_ document: ConfigurationDocument, repeatID: String, fault: String) async throws {
    let app = RepeatTestApplication()
    let before = try #require(document.file).encoded()
    var captures = 0
    var opened = [String]()
    var release: CheckedContinuation<Void, Never>?
    let runner = ServiceRunner(frontmostApplication: { app }, captureContext: { references, _ in
      #expect(references == [.pasteboard])
      captures += 1
      // A provider can finish successfully after cancellation or recovery.
      if captures == 2 { await withCheckedContinuation { release = $0 } }
      return ["PASTEBOARD": "https://example.invalid/\(captures)"]
    }, openSavedDestination: { url, _ in
      opened.append(url.lastPathComponent)
      return true
    }, openEditor: { Issue.record("Unexpected editor launch") })
    defer { release?.resume(); runner.stop() }
    runner.loadConfiguration(document)
    #expect(try await runner.run("open") == .succeeded)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run(repeatID, origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
    }
    try #require(captures == 1)
    let replay = Task { try await runner.run(repeatID) }
    let deadline = ContinuousClock.now + .seconds(2)
    while release == nil, ContinuousClock.now < deadline { await Task.yield() }
    let continuation = try #require(release)
    let failure: ServiceIPC.Failure
    switch fault {
    case "cancel":
      replay.cancel()
      failure = .runCancelled
    case "reload":
      runner.configurationReloadFailed = true
      runner.loadConfiguration(document)
      failure = .staleConfiguration
    default:
      runner.setWorkflowsEnabled(false)
      runner.setWorkflowsEnabled(true)
      failure = .workflowsPaused
    }
    release = nil
    continuation.resume()
    await #expect(throws: failure) { try await replay.value }
    #expect(opened == ["1"])
    if fault == "pause" {
      #expect(try await runner.run(repeatID) == .noOp)
      #expect(try await runner.run("open") == .succeeded)
    }
    #expect(try await runner.run(repeatID) == .succeeded)
    #expect(opened == (fault == "pause" ? ["1", "3", "4"] : ["1", "3"]))
    #expect(try runner.configuration?.file?.encoded() == before)
  }

  @Test(arguments: [false, true], [false, true])
  func `pausing during context capture rejects the pending run`(
    replaying: Bool,
    resumeBeforeCaptureEnds: Bool,
  ) async throws {
    let (captureStarted, started) = AsyncStream<Void>.makeStream()
    let (captureRelease, release) = AsyncStream<Void>.makeStream()
    var captures = 0
    var opens = 0
    let runner = ServiceRunner(captureContext: { _, _ in
      captures += 1
      if !replaying || captures > 1 {
        started.yield()
        for await _ in captureRelease { break }
      }
      return ["PASTEBOARD": Bundle.main.bundleURL.path]
    }, openEditor: { opens += 1 })
    try await runner.loadConfiguration(snapshot())
    if replaying { #expect(try await runner.run("open") == .succeeded) }

    let run = Task {
      defer { started.finish() }
      return try await runner.run(replaying ? "repeat" : "open")
    }
    defer { release.finish() }
    for await _ in captureStarted { break }
    runner.setWorkflowsEnabled(false)
    if resumeBeforeCaptureEnds { runner.setWorkflowsEnabled(true) }
    release.yield()

    await #expect(throws: ServiceIPC.Failure.workflowsPaused) { try await run.value }
    runner.setWorkflowsEnabled(true)
    #expect(try await runner.run("repeat") == .noOp)
    #expect(opens == (replaying ? 1 : 0))
  }

  @Test(arguments: [false, true])
  func `configuration revision is checked again after preflight`(replaying: Bool) async throws {
    let (captureStarted, started) = AsyncStream<Void>.makeStream()
    let (captureRelease, release) = AsyncStream<Void>.makeStream()
    var captures = 0
    var opens = 0
    let runner = ServiceRunner(captureContext: { _, _ in
      captures += 1
      if captures == (replaying ? 2 : 1) {
        started.yield()
        for await _ in captureRelease { break }
      }
      return ["PASTEBOARD": Bundle.main.bundleURL.path]
    }, openEditor: { opens += 1 })
    let original = try await snapshot()
    let changed = try await ConfigurationWriter.prepareEdit(in: original) { file in
      file.configurations[0].groups[0].workflows[2].name = "Unrelated edit"
    }.document
    runner.loadConfiguration(original)
    if replaying { #expect(try await runner.run("open") == .succeeded) }
    let run = Task {
      defer { started.finish() }
      return try await runner.run(replaying ? "repeat" : "open")
    }
    defer { release.finish() }
    for await _ in captureStarted { break }
    await #expect(throws: ServiceIPC.Failure.workflowBusy) { try await runner.run("last-app") }
    runner.loadConfiguration(changed)
    // Returning to identical bytes must not revive a run from before the edit.
    runner.loadConfiguration(original)
    release.yield()

    await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await run.value }
    #expect(try await runner.run("repeat") == .noOp)
    #expect(opens == (replaying ? 1 : 0))
    #expect(try await runner.run("open") == .succeeded)
    #expect(opens == (replaying ? 2 : 1))
  }

  @Test func `failed reload blocks replay and same snapshot recovery preserves history`() async throws {
    var captures = 0
    let runner = ServiceRunner(captureContext: { _, _ in
      captures += 1
      if captures == 1 { throw TestFailure.stopped }
      return ["PASTEBOARD": Bundle.main.bundleURL.path]
    }, openEditor: {})
    let document = try await snapshot()
    runner.loadConfiguration(document)
    await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run("open") }
    #expect(try await runner.run("repeat") == .noOp)
    #expect(try await runner.run("open") == .succeeded)
    runner.configurationReloadFailed = true
    await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await runner.run("repeat") }
    runner.loadConfiguration(document)
    #expect(try await runner.run("repeat") == .succeeded)
  }
}
