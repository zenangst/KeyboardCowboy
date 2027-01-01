import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@MainActor
struct WorkflowEditorLaunchTests {
  @Test func `selects the requested workflow on the first configuration snapshot only`() async throws {
    try await withEditor(arguments: [Self.request("café")]) { editor, location, source in
      #expect(editor.workflowAddress == .init(configurationID: "work", groupID: "tools", workflowID: "café"))
      let savedSource = try Data(contentsOf: location.url)
      #expect(savedSource == source)

      editor.selectConfiguration("home")
      editor.selectWorkflow("second")
      let text = try #require(String(bytes: source, encoding: .utf8))
      let replacement = Data(text.replacingOccurrences(of: "\"Target\"", with: "\"Updated\"").utf8)
      try replacement.write(to: location.url, options: .atomic)
      try await waitForSnapshot(replacement, in: editor)
      #expect(editor.selectedWorkflowID == "second")
    }
  }

  @Test(arguments: [
    ["--edit-workflow=+"],
    ["--edit-workflow=/w=="],
    ["--edit-workflow="],
    [request("missing")],
    [request("duplicate")],
    [request("café"), request("second")],
  ])
  func `ignores invalid, missing and ambiguous requests`(_ arguments: [String]) async throws {
    try await withEditor(arguments: arguments) { editor, _, _ in
      #expect(editor.selectedConfigurationID == "home")
      #expect(editor.workflowAddress == nil)
    }
  }

  private nonisolated static func request(_ id: String) -> String {
    "--edit-workflow=\(Data(id.utf8).base64EncodedString())"
  }

  private func withEditor(
    arguments: [String], check: (EditorConfiguration, ConfigurationLocation, Data) async throws -> Void,
  ) async throws {
    let source = Data("""
    {"schemaVersion":1,"requiresActivationReview":false,"configurations":[
      {"id":"home","name":"Home","groups":[
        {"id":"tools","name":"Tools","symbol":"folder","color":"#000","isEnabled":true,"workflows":[
          {"id":"second","name":"Second","isEnabled":true,"commands":[]},
          {"id":"duplicate","name":"Duplicate 1","isEnabled":true,"commands":[]}
        ]}
      ]},
      {"id":"work","name":"Work","groups":[
        {"id":"tools","name":"Tools","symbol":"folder","color":"#000","isEnabled":true,"workflows":[
          {"id":"café","name":"Target","isEnabled":false,"commands":[]},
          {"id":"duplicate","name":"Duplicate 2","isEnabled":true,"commands":[]}
        ]}
      ]}
    ]}
    """.utf8)
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: "workflows.json")
    try source.write(to: url)
    let arguments = ["--configuration", url.path] + arguments
    let location = try ConfigurationLocation.resolve(in: arguments)
    let editor = EditorConfiguration(arguments: arguments)
    let observer = Task { await editor.watchConfiguration() }
    defer { observer.cancel() }

    try await waitForSnapshot(source, in: editor)
    try await check(editor, location, source)
    observer.cancel()
    await observer.value
  }

  private func waitForSnapshot(_ source: Data, in editor: EditorConfiguration) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while editor.document?.source != source, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(editor.document?.source == source)
  }
}
