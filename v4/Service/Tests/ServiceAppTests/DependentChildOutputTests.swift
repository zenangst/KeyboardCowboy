import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct DependentChildOutputTests {
  enum Result: CaseIterable, Sendable {
    case valid, missing, invalid, cancelled, overwrittenOnReturn

    func value() -> String? {
      switch self {
      case .valid: return "valid"
      case .missing, .overwrittenOnReturn: return nil
      case .invalid: return "invalid\0text"
      case .cancelled:
        withUnsafeCurrentTask { $0?.cancel() }
        return "discarded"
      }
    }
  }

  @Test(arguments: Result.allCases)
  func `a saved parent stops on failed child output before any following action`(_ result: Result) async throws {
    let document = try documentWithChildScript(overwriting: result == .overwrittenOnReturn)
    var trace: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { nil },
      hasAccessibility: { false },
      canPost: { false },
      makeScriptDispatcher: { makeDispatcher { _, _ in result.value() } },
      openSavedDestination: { url, _ in
        trace.append(url.path)
        return true
      },
      openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)

    switch result {
    case .valid:
      #expect(try await runner.run("parent") == .succeeded)
      #expect(trace == ["/child", "/valid"])
    case .overwrittenOnReturn:
      #expect(try await runner.run("parent") == .succeeded)
      #expect(trace == ["/child", "/"])
    case .missing, .invalid:
      await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run("parent") }
      #expect(trace.isEmpty)
    case .cancelled:
      await #expect(throws: ServiceIPC.Failure.runCancelled) { try await runner.run("parent") }
      #expect(trace.isEmpty)
    }
  }

  private func documentWithChildScript(overwriting: Bool) throws -> ConfigurationDocument {
    let script = Command.Script(
      kind: .appleScript(variant: .regular), source: .inline("return \"fixture\""),
      meta: .init(id: "producer", name: "display", variableName: "result"),
    )
    let child = ConfigurationDocument.Workflow(id: "child", name: "Child", isEnabled: true, commands: [
      .init(id: script.id, name: script.name, isEnabled: true, kind: "scriptCommand", content: .script(script)),
      Self.open("https://example.invalid/child", id: "child-followup"),
    ])
    let call = Command.WorkflowCall(
      workflowID: "child", meta: .init(id: "call", variableName: overwriting ? "result" : nil),
    )
    let parent = ConfigurationDocument.Workflow(id: "parent", name: "Parent", isEnabled: true, commands: [
      .init(id: call.id, name: "", isEnabled: true, kind: "runWorkflow", content: .runWorkflow(call)),
      Self.open("https://example.invalid/$result", id: "parent-consumer"),
    ])
    let group = ConfigurationDocument.Group(
      id: "group", name: "Group", symbol: "", color: "", isEnabled: true, workflows: [parent, child],
    )
    let configuration = ConfigurationDocument.Configuration(id: "fixture", name: "", groups: [group])
    return try ConfigurationReader.parse(
      ConfigurationFile(configurations: [configuration], requiresActivationReview: false).encoded(),
    )
  }

  private nonisolated static func open(_ path: String, id: String) -> ConfigurationDocument.CommandRow {
    let command = Command.Open(path: path, meta: .init(id: id))
    return .init(id: id, name: "", isEnabled: true, kind: "openCommand", content: .open(command))
  }
}
