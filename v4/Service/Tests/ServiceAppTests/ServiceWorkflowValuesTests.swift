import Commands
import Configuration
import Foundation
@testable import ServiceApp
import Testing
import WorkflowRuntime

private func loadWorkflowFixture(_ filename: String) throws -> ConfigurationDocument.Workflow {
  let file = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Scripts/Fixtures/\(filename)")
  let document = try ConfigurationReader.load(from: file)
  return try #require(document.configurations.first?.groups.first?.workflows.first)
}

@Test func shortcutWorkflowOutputUsesV3Formatting() {
  #expect(ServiceWorkflowValues.shortcutOutput(name: "Probe", stdout: "\n🧪 result \n\n") == "Probe 🧪 result ")
  #expect(ServiceWorkflowValues.shortcutOutput(name: "Probe", stdout: "") == "Probe ")
  #expect(ServiceWorkflowValues.shortcutOutput(name: "Probe", stdout: nil) == "Probe")
}

@Test @MainActor func savedShortcutOutputReachesLaterTextStep() async throws {
  let workflow = try loadWorkflowFixture("SavedShortcutOutputWorkflow.json")
  guard case .steps(let supported) = workflow.executionSupport, supported.count == 2,
        case .shortcut(let shortcut) = supported[0], case .text(let text) = supported[1] else {
    Issue.record("Expected a saved shortcut followed by Text")
    return
  }

  let request = WorkflowRuntime.Request<Bool>(workflowID: workflow.id, origin: .manual, steps: [
    .init(metadata: shortcut.meta, payload: true), .init(metadata: text.meta, payload: false),
  ])
  let executor = WorkflowRuntime.Executor<Bool, String> { step, _, context in
    if step.payload {
      return .init(snapshot: context.snapshot, output: ServiceWorkflowValues.shortcutOutput(
        name: shortcut.name, stdout: "🧪 $other\n",
      ))
    }

    let resolved = try ServiceWorkflowValues.resolve(text, variables: context.variables)
    return .init(snapshot: resolved.input, output: "")
  }
  let result = try await executor.run(request, from: .init(snapshot: "", variables: ["other": "not recursively expanded"]))
  #expect(result.context.snapshot == "[Shortcut result: 🧪 $other]")
}

@Test @MainActor func savedShortcutOutputReachesLaterOpenStep() async throws {
  let workflow = try loadWorkflowFixture("SavedShortcutOutputOpenWorkflow.json")
  guard case .steps(let supported) = workflow.executionSupport, supported.count == 2,
        case .shortcut(let shortcut) = supported[0], case .open(let open) = supported[1] else {
    Issue.record("Expected a saved shortcut followed by Open")
    return
  }

  let request = WorkflowRuntime.Request<Bool>(workflowID: workflow.id, origin: .manual, steps: [
    .init(metadata: shortcut.meta, payload: true), .init(metadata: open.meta, payload: false),
  ])
  let executor = WorkflowRuntime.Executor<Bool, URL?> { step, _, context in
    if step.payload {
      return .init(snapshot: context.snapshot, output: ServiceWorkflowValues.shortcutOutput(
        name: shortcut.name, stdout: "hello world\n",
      ))
    }

    let resolved = try ServiceWorkflowValues.resolve(open, variables: context.variables)
    #expect(resolved.output == "Open local URL")
    return .init(snapshot: resolved.url, output: resolved.output)
  }
  let result = try await executor.run(request, from: .init(snapshot: nil))
  let url = try #require(result.context.snapshot)
  #expect(url.host == "127.0.0.1")
  #expect(url.port == 8080)
  #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [
    .init(name: "value", value: "Shortcut result: hello world"),
  ])
}

@Test func savedOpenResolvesLocalPathsAndUsesThePathWhenUnnamed() throws {
  let command = Command.Open(path: "$base/$file", meta: .init(name: ""))
  let result = try ServiceWorkflowValues.resolve(command, variables: ["base": "/tmp", "file": "a file.txt"])
  #expect(result.url.isFileURL && result.url.path == "/tmp/a file.txt")
  #expect(result.output == "/tmp/a file.txt")
}

@Test(arguments: [
  "custom:payload", "file://remote.example/tmp/file", "https:/missing-host", "relative/file", "https://example.com/\0",
  String(repeating: "/", count: 16_385),
])
func savedOpenRejectsInvalidResolvedDestinations(_ value: String) {
  #expect(throws: ServiceWorkflowValues.Failure.invalidOpenDestination) {
    try ServiceWorkflowValues.resolve(Command.Open(path: "$value"), variables: ["value": value])
  }
}

@Test func savedTextExpansionKeepsModesActionsAndUnknownPlaceholders() throws {
  let text = Command.Text.Insertion(input: "$name / $names / $unknown / $name", mode: .paste, actions: [.insertEnter])
  let expanded = try ServiceWorkflowValues.resolve(text, variables: ["name": "one", "names": "many", "": "ignored"])
  #expect(expanded.input == "one / many / $unknown / one")
  #expect(expanded.mode == .paste && expanded.actions == [.insertEnter] && expanded.meta == text.meta)
  #expect(try ServiceWorkflowValues.resolve(text, variables: [:]) == text)
}

@Test func savedTextExpansionEnforcesLimitsBeforeInsertion() throws {
  let typing = Command.Text.Insertion(input: "$value", mode: .typing)
  let paste = Command.Text.Insertion(input: "$value$value", mode: .paste)
  #expect(throws: ServiceWorkflowValues.Failure.invalidText) {
    try ServiceWorkflowValues.resolve(typing, variables: ["value": String(repeating: "x", count: 257)])
  }
  #expect(throws: ServiceWorkflowValues.Failure.invalidText) {
    try ServiceWorkflowValues.resolve(paste, variables: ["value": String(repeating: "é", count: 4_097)])
  }
  #expect(throws: ServiceWorkflowValues.Failure.invalidText) {
    try ServiceWorkflowValues.resolve(typing, variables: ["value": "a\0b"])
  }
}

@Test func savedTextUsesCapturedSelectionAndFilePathBeforeRuntimeValues() throws {
  let template = Command.Text.Insertion(input: "$SELECTED_TEXT\n$FILEPATH\n$result")
  let variables = ServiceWorkflowValues.inputVariables(
    ["SELECTED_TEXT": "not the snapshot", "result": "from earlier step"],
    snapshot: ["SELECTED_TEXT": "selected $result", "FILEPATH": "/tmp/a file.txt"],
  )
  #expect(try ServiceWorkflowValues.resolve(template, variables: variables).input ==
    "selected $result\n/tmp/a file.txt\nfrom earlier step")
}

@Test func focusedDocumentPathAcceptsOnlyLocalFiles() {
  #expect(ServiceWorkflowContext.localDocumentPath("file:///tmp/a%20file.txt") == "/tmp/a file.txt")
  #expect(ServiceWorkflowContext.localDocumentPath("/tmp/a file.txt") == "/tmp/a file.txt")
  #expect(ServiceWorkflowContext.localDocumentPath("file://other.example/tmp/file") == nil)
  #expect(ServiceWorkflowContext.localDocumentPath("https://example.com/document") == nil)
  #expect(ServiceWorkflowContext.localDocumentPath("relative/file") == nil)
}

@Test func savedOpenFailsWhenItsRequestedFilePathIsUnavailable() throws {
  let command = Command.Open(path: "https://example.com/?document=$FILEPATH")
  #expect(throws: ServiceWorkflowValues.Failure.invalidOpenDestination) {
    try ServiceWorkflowValues.resolve(command, variables: [:])
  }
  let result = try ServiceWorkflowValues.resolve(Command.Open(path: "$FILEPATH"), variables: [
    "FILEPATH": "/tmp/a file.txt",
  ])
  #expect(result.url.isFileURL && result.url.path == "/tmp/a file.txt")
}
