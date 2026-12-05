import Commands
import Configuration
import Foundation
@testable import ServiceApp
import Testing
import WorkflowRuntime

@Test func shortcutWorkflowOutputUsesV3Formatting() {
  #expect(ServiceWorkflowValues.shortcutOutput(name: "Probe", stdout: "\n🧪 result \n\n") == "Probe 🧪 result ")
  #expect(ServiceWorkflowValues.shortcutOutput(name: "Probe", stdout: "") == "Probe ")
  #expect(ServiceWorkflowValues.shortcutOutput(name: "Probe", stdout: nil) == "Probe")
}

@Test @MainActor func savedShortcutOutputReachesLaterTextStep() async throws {
  let file = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Scripts/Fixtures/SavedShortcutOutputWorkflow.json")
  let document = try ConfigurationReader.load(from: file)
  let workflow = try #require(document.configurations.first?.groups.first?.workflows.first)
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
