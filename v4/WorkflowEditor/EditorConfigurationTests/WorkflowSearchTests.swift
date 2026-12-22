import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@MainActor
struct WorkflowSearchTests {
  @Test func `name matches open the exact workflow across configurations and groups without saving`() async throws {
    let source = """
    {"schemaVersion":1,"requiresActivationReview":false,"configurations":[
      {"id":"home","name":"Home","groups":[
        {"id":"shared","name":"Default","symbol":"folder","color":"#000","isEnabled":true,"workflows":[
          {"id":"coffee","name":"Café Break","isEnabled":true,"commands":[]}
        ]},
        {"id":"other","name":"Café Tools","symbol":"folder","color":"#000","isEnabled":true,"workflows":[
          {"id":"coffee","name":"Café Break","isEnabled":true,"commands":[]},
          {"id":"notes","name":"Notes","isEnabled":true,"commands":[]}
        ]}
      ]},
      {"id":"work","name":"Work","groups":[
        {"id":"shared","name":"Work Default","symbol":"folder","color":"#000","isEnabled":true,"workflows":[]},
        {"id":"other","name":"Work Tools","symbol":"folder","color":"#000","isEnabled":true,"workflows":[
          {"id":"coffee","name":"Café Break","isEnabled":false,"commands":[]}
        ]}
      ]}
    ]}
    """
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    try await withEditor(source, defaults: defaults) { editor, location in
      #expect(editor.workflowSearchResults(matching: "").isEmpty)
      #expect(editor.workflowSearchResults(matching: "Tools").isEmpty)
      let results = editor.workflowSearchResults(matching: "CAFE")
      #expect(results.map(\.name) == ["Café Break", "Café Break", "Café Break"])
      #expect(results.map(\.configurationName) == ["Home", "Home", "Work"])
      #expect(results.map(\.groupName) == ["Default", "Café Tools", "Work Tools"])
      #expect(Set(results.map(\.id)).count == 3)
      #expect(editor.selectedConfigurationID == "home")
      #expect(editor.selectedGroupID == "shared")
      #expect(editor.selectedWorkflowID == nil)

      let destination = try #require(results.last)
      #expect(editor.selectWorkflowSearchResult(destination))
      #expect(editor.workflowAddress == destination.id)
      #expect(editor.selectedGroup?.name == "Work Tools")
      #expect(editor.selectedWorkflow?.isEnabled == false)
      #expect(try ConfigurationReader.read(from: location.url) == Data(source.utf8))
    }

    try await withEditor(source, defaults: defaults) { editor, _ in
      #expect(editor.selectedConfigurationID == "work")
      #expect(editor.selectedGroupID == "other")
      #expect(editor.selectedWorkflowID == "coffee")
    }

    let removed = source.replacingOccurrences(of: "\"id\":\"work\"", with: "\"id\":\"replacement\"")
    try await withEditor(removed, defaults: defaults) { editor, _ in
      #expect(editor.selectedConfigurationID == "home")
      #expect(editor.selectedWorkflowID == nil)
    }
  }

  @Test func `ambiguous paths are skipped even if only one sibling matches`() async throws {
    try await withEditor("""
    [
      {"id":"valid","name":"Valid","groups":[
        {"id":"valid","name":"Valid","workflows":[
          {"id":"duplicate","name":"Find Workflow"}, {"id":"duplicate","name":"Unrelated"},
          {"id":"valid","name":"Find Safe"}
        ]},
        {"id":"duplicate","name":"Group A","workflows":[{"id":"group","name":"Find Group"}]},
        {"id":"duplicate","name":"Group B","workflows":[]}
      ]},
      {"id":"duplicate","name":"Config A","groups":[
        {"id":"config","name":"Group","workflows":[{"id":"config","name":"Find Config"}]}
      ]},
      {"id":"duplicate","name":"Config B","groups":[]}
    ]
    """) { editor, _ in
      #expect(editor.workflowSearchResults(matching: "Find").map(\.name) == ["Find Safe"])
    }
  }

  @Test func `a result from a previous snapshot cannot select a reused address`() async throws {
    let source = """
    [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group",
      "workflows":[{"id":"workflow","name":"Original"}]}]}]
    """
    try await withEditor(source) { editor, location in
      let stale = try #require(editor.workflowSearchResults(matching: "Original").first)
      let replacement = Data(source.replacingOccurrences(of: "Original", with: "Replacement").utf8)
      try replacement.write(to: location.url, options: .atomic)
      try await waitForSnapshot(replacement, in: editor)

      #expect(!editor.selectWorkflowSearchResult(stale))
      #expect(editor.selectedWorkflowID == nil)
      let current = try #require(editor.workflowSearchResults(matching: "Replacement").first)
      #expect(current.id == stale.id)
      #expect(editor.selectWorkflowSearchResult(current))
      #expect(editor.selectedWorkflow?.name == "Replacement")
    }
  }

  private func withEditor(
    _ source: String, defaults: UserDefaults? = nil,
    check: (EditorConfiguration, ConfigurationLocation) async throws -> Void,
  ) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    defer { try? FileManager.default.removeItem(at: home) }

    let bytes = Data(source.utf8)
    try bytes.write(to: location.url)
    let editor = EditorConfiguration(selectionDefaults: defaults)
    let observer = Task { await editor.watchConfiguration(at: location) }
    defer { observer.cancel() }

    try await waitForSnapshot(bytes, in: editor)
    try await check(editor, location)
    observer.cancel()
    await observer.value
  }

  private func waitForSnapshot(_ bytes: Data, in editor: EditorConfiguration) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while editor.document?.source != bytes, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(editor.document?.source == bytes)
  }
}
