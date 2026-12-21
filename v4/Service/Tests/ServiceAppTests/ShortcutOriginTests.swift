import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
@Test func `shortcut approval does not authorize automatic origins`() async throws {
  let fixture = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../../Scripts/Fixtures/SavedNestedWorkflow.json")
    .standardizedFileURL
  let document = try ConfigurationReader.load(from: fixture)
  var dispatched: [String] = []
  let runner = ServiceRunner(frontmostApplication: { nil }, recordAction: { action in
    if case let .shortcut(id, _) = action { dispatched.append(id.uuidString) }
  }, openEditor: {})
  defer { runner.stop() }
  runner.loadConfiguration(document)
  let origins: [WorkflowRuntime.Origin] = [
    .keyboardTrigger(processIdentifier: -1),
    .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
  ]
  for id in ["child", "parent"] {
    for origin in origins {
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run(id, origin: origin) }
    }
  }
  #expect(dispatched.isEmpty)
  #expect(try await runner.run("child") == .succeeded)
  #expect(dispatched == ["00000000-0000-0000-0000-000000000000"])

  let legacyName = try #require(String(data: document.source, encoding: .utf8))
    .replacingOccurrences(of: "00000000-0000-0000-0000-000000000000", with: "Legacy Shortcut Name")
  try runner.loadConfiguration(ConfigurationReader.parse(Data(legacyName.utf8)))
  for id in ["child", "parent"] {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run(id) }
  }
  #expect(dispatched.count == 1)
}
