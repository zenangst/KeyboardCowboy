import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Spaces
import Testing

@MainActor
@Test func `cancelled manual runs stop before preflight`() async {
  let runner = ServiceRunner { Issue.record("A cancelled run opened the editor") }
  let saved = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await runner.run("missing")
  }
  let direct = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await runner.run(.openURL, argument: nil, includeOutput: false)
  }
  await #expect(throws: ServiceIPC.Failure.runCancelled) { try await saved.value }
  await #expect(throws: ServiceIPC.Failure.runCancelled) { try await direct.value }
}

@MainActor
@Test(arguments: [false, true])
func `cancelling manual runs reaches the scheduler`(nested: Bool) async throws {
  let bundlePath = Bundle.main.bundleURL.path
  let document = try nested ? nestedWorkflow(opening: bundlePath) : nil
  var effects = 0
  let runner = ServiceRunner {
    effects += 1
    if effects == 1 { try await Task.sleep(for: .seconds(2)) }
  }
  if let document { runner.loadConfiguration(document) }
  let run = Task {
    if nested { return try await runner.run("parent") }
    return try await runner.run(.openFile, argument: bundlePath, includeOutput: false).outcome
  }
  defer { run.cancel() }
  let deadline = ContinuousClock.now + .seconds(1)
  while effects == 0, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(1))
  }
  try #require(effects == 1)
  run.cancel()
  await #expect(throws: ServiceIPC.Failure.runCancelled) { try await run.value }
  #expect(effects == 1)

  let next = try await runner.run(.openFile, argument: bundlePath, includeOutput: false)
  #expect(next.outcome == .succeeded)
  #expect(effects == 2)
}

@MainActor
@Test func `replacement after a child effect prevents the stale parent tail`() async throws {
  let original = try nestedWorkflow(opening: Bundle.main.bundleURL.path)
  let next = try ConfigurationReader.parse(original.source + Data("\n".utf8))
  var effects = 0
  var replace: () -> Void = {}
  let runner = ServiceRunner {
    effects += 1
    if effects == 1 { replace() }
  }
  defer { runner.stop() }
  replace = { [weak runner] in runner?.loadConfiguration(next) }
  runner.loadConfiguration(original)
  await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await runner.run("parent") }
  #expect(effects == 1)
  #expect(try await runner.run("parent") == .succeeded)
  #expect(effects == 3)
}

@Test @MainActor func `diagnostics correlate nested commands and preflight failures without private values`(
) async throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let log = RunDiagnostics(directory: directory)
  RunDiagnostics.active = log
  defer { RunDiagnostics.active = nil }
  let runner = ServiceRunner {}
  defer { runner.stop() }
  try runner.loadConfiguration(nestedWorkflow(opening: Bundle.main.bundleURL.path))
  #expect(try await runner.run("parent") == .succeeded)
  await #expect(throws: ServiceIPC.Failure.workflowNotFound) { try await runner.run("private-missing") }
  log.close()
  let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
  let text = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
  #expect(!text.contains("private-missing") && !text.contains("parent") && !text.contains(Bundle.main.bundleURL.path))
  #expect(text.contains("finish error=workflowNotFound"))
  let lines = text.split(separator: "\n")
  let dispatch = try #require(lines.first { $0.contains("dispatch action=childWorkflow") })
  let run = try #require(dispatch.split(separator: " ").first { $0.hasPrefix("run=") })
  let related = lines.filter { $0.contains(run) }
  #expect(related.count { $0.contains("dispatch action=open") } == 2)
  #expect(related.contains { $0.contains("finish outcome=succeeded") && $0.contains(" ms=") })
  #expect(ServiceRunner.Action.searchFieldText("private-text").diagnosticName == "searchFieldText")

  let cancelled = ServiceRunner(captureContext: { _, _ in throw CancellationError() },
                                openEditor: { Issue.record("Unexpected dispatch") })
  defer { cancelled.stop() }
  try cancelled.loadConfiguration(nestedWorkflow(opening: "$PASTEBOARD"))
  await #expect(throws: ServiceIPC.Failure.runCancelled) { try await cancelled.run("child") }
  log.close()
  let updated = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
  #expect(updated.contains("preflight failed reason=cancelled"))
  #expect(!updated.contains("PASTEBOARD"))
}

@Test @MainActor func `diagnostics separate action failures without recording error payloads`() async throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let log = RunDiagnostics(directory: directory)
  RunDiagnostics.active = log
  defer { RunDiagnostics.active = nil }
  let document = try nestedWorkflow(opening: Bundle.main.bundleURL.path)
  let cases: [(any Error, String)] = [
    (CancellationError(), "cancelled"),
    (InlineShellLaunchFailure.authorization(.inlineShellApprovalRequired), "authorization.inlineShellApprovalRequired"),
    (InlineShellLaunchFailure.dispatch, "execution.shell"),
    (ApplicationSpaceOpen.Failure.windowNotFocused, "verification.windowNotFocused"),
    (Spaces.Navigator.Failure.destinationNotReached, "verification.destinationNotReached"),
    (Spaces.Navigator.Failure.permissionRequired, "authorization.permissionRequired"),
    (NSError(domain: "private-domain", code: 1, userInfo: [NSLocalizedDescriptionKey: "private-output"]), "NSError"),
  ]
  for (failure, reason) in cases {
    let runner = ServiceRunner { throw failure }
    defer { runner.stop() }
    runner.loadConfiguration(document)
    await #expect(throws: ServiceIPC.Failure.self) { try await runner.run("parent") }
    log.close()
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    let text = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
    #expect(text.contains("failed action=open reason=\(reason) "))
    #expect(!text.contains("private-"))
  }
}

private func nestedWorkflow(opening path: String) throws -> ConfigurationDocument {
  let fixture = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "Scripts/Fixtures/SavedNestedWorkflow.json")
  let document = try ConfigurationReader.load(from: fixture)
  var file = try #require(document.file)
  let encodedPathData = try JSONEncoder().encode(path)
  let encodedPath = try #require(String(data: encodedPathData, encoding: .utf8))
  let open = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(#"""
  {"id":"open","name":"Open","content":{"open":{"_0":{"path":\#(encodedPath),"meta":{"id":"open","name":"Open",\#
  "enabled":true}}}}}
  """#.utf8))
  file.configurations[0].groups[0].workflows[0].commands[1] = open
  file.configurations[0].groups[0].workflows[1].commands = [open]
  return try ConfigurationReader.parse(JSONEncoder().encode(file))
}
