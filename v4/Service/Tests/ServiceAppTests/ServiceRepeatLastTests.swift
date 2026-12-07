import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct ServiceRepeatLastTests {
  private enum TestFailure: Error { case stopped }

  private func snapshot() async throws -> ConfigurationDocument {
    let fixture = URL(filePath: #filePath)
      .deletingLastPathComponent()
      .appending(path: "../../../Scripts/Fixtures/LegacyRepeatLastWorkflow.json")
      .standardizedFileURL
    let pending = try await ConfigurationWriter.prepareLegacyImport(from: fixture).document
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
      try await runner.run("repeat", origin: .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"))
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
    #expect(try await runner.run(.openFile, argument: Bundle.main.bundleURL.path, includeOutput: false).outcome == .succeeded)
    #expect(try await runner.run("repeat") == .noOp)
    #expect(try await runner.run(
      "open", origin: .applicationTrigger(bundleIdentifier: "com.example.repeat-last-test", context: "activated"),
    ) == .noOp)
    #expect(try await runner.run("repeat") == .noOp)
  }

  @Test(arguments: [false, true])
  func `configuration revision is checked again after preflight`(replaying: Bool) async throws {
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

    if replaying {
      await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await run.value }
    } else {
      #expect(try await run.value == .succeeded)
    }
    #expect(try await runner.run("repeat") == .noOp)
    #expect(opens == 1)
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
