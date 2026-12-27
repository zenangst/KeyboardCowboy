import Commands
@testable import Configuration
import Darwin
import Foundation
import ScriptingFeature
@testable import ServiceApp
import Testing
@testable import WorkflowRuntime

@MainActor
struct DependentScriptStopTests {
  enum Fixture: String, CaseIterable {
    case invalidUTF8, earlyNonzero, partialExit, unclosedStdout, nul, oversized, oversizedAfterExpansion, cancelled

    var source: String {
      switch self {
      case .invalidUTF8: "#!/bin/sh\n" + #"printf '\377'; printf diagnostic >&2"#
      case .earlyNonzero: "/usr/bin/false; /usr/bin/printf unexpected"
      case .partialExit: "#!/bin/sh\nprintf partial; exit 7"
      case .unclosedStdout: "#!/bin/sh\n(/bin/sleep 3; printf late) &\nprintf partial"
      case .nul: "#!/bin/sh\n" + #"printf 'part\000ial'"#
      case .oversized: "#!/bin/sh\nprintf '%016385d' 0"
      case .oversizedAfterExpansion: "#!/bin/sh\nprintf '%016384d' 0"
      case .cancelled: "#!/bin/sh\nprintf cancelled"
      }
    }

    var direct: Bool { self == .earlyNonzero }
  }

  @Test(arguments: Fixture.allCases)
  func `dependent script stops before the next step`(_ fixture: Fixture) async {
    let events = Events()
    let dispatcher = ScriptCommandDispatcher(.production)
    let executor = WorkflowRuntime.Executor<ServiceRunner.Action, ServiceRunner.RunState>(
      failurePolicy: { _, _, _ in .abort },
      dispatch: { step, request, context in
        events.steps.append(step.metadata.id)
        if step.metadata.id == "p" {
          let input = ServiceRunner.Dispatcher.Input(step: step, request: request, context: context, frontmost: nil)
          let consumers = input.dependentScriptOutput
          #expect(consumers.count == 1)
          let output = try await dispatcher.executeReviewedInlineShell(
            usesLegacyDirectShell: fixture.direct, dependentOutput: !consumers.isEmpty,
          ) {
            if fixture == .cancelled { withUnsafeCurrentTask { $0?.cancel() } }
            return fixture.source
          }
          try input.validateScriptOutput(output, usedBy: consumers)
          return .init(snapshot: context.snapshot, output: output ?? "")
        }
        if step.metadata.id == "text", case let .text(insertion) = step.payload {
          let resolved = try ServiceWorkflowValues.resolve(insertion, variables: context.variables)
          events.inserted.append(resolved.input)
        }
        return .init(snapshot: context.snapshot, output: "")
      },
    )
    let request = WorkflowRuntime.Request<ServiceRunner.Action>(workflowID: "fixture", origin: .manual, steps: [
      .init(metadata: .init(id: "p", variableName: "result"), payload: .text(.init(input: "producer fixture"))),
      .init(metadata: .init(id: "next"), payload: .text(.init(input: "receipt-free effect recorder"))),
      .init(
        metadata: .init(id: "text"),
        payload: .text(.init(input: fixture == .oversizedAfterExpansion ? "!$result" : "$result")),
      ),
    ])
    let task = Task { try await executor.run(request, from: .init(snapshot: .init())) }
    if fixture == .cancelled {
      await #expect(throws: CancellationError.self) { try await task.value }
    } else {
      await #expect(throws: (any Error).self) { try await task.value }
    }
    #expect(events.steps == ["p"])
    #expect(events.inserted.isEmpty)
  }

  @Test func `standalone scripts keep original display output rules`() async throws {
    let dispatcher = ScriptCommandDispatcher(.production)
    let fallback = try await dispatcher.executeReviewedInlineShell(usesLegacyDirectShell: false) {
      Fixture.invalidUTF8.source
    }
    let direct = try await dispatcher.executeReviewedInlineShell(usesLegacyDirectShell: true) {
      Fixture.earlyNonzero.source
    }
    #expect(fallback == "diagnostic")
    #expect(direct == "unexpected")
  }

  @Test func `dependent output preserves valid bytes and empty stdout`() async throws {
    let dispatcher = ScriptCommandDispatcher(.production)
    let output = try await dispatcher.executeReviewedInlineShell(usesLegacyDirectShell: false, dependentOutput: true) {
      "#!/bin/sh\nprintf '%s' 'fixture'; printf diagnostic >&2"
    }
    let empty = try await dispatcher.executeReviewedInlineShell(usesLegacyDirectShell: false, dependentOutput: true) {
      "#!/bin/sh\nprintf diagnostic >&2"
    }
    #expect(output == "fixture")
    #expect(empty == "")
  }

  @Test func `dependent output cancellation reaps the launched direct child`() async throws {
    let marker = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let path = marker.path.replacingOccurrences(of: "'", with: "'\\''")
    let script = "#!/bin/sh\nprintf '%s' $$ > '\(path)'\nexec /bin/sleep 5"
    let dispatcher = ScriptCommandDispatcher(.production)
    let task = Task {
      try await dispatcher.executeReviewedInlineShell(usesLegacyDirectShell: false, dependentOutput: true) { script }
    }
    defer {
      task.cancel()
      try? FileManager.default.removeItem(at: marker)
    }
    var pid: Int32?
    for _ in 0 ..< 100 {
      if let value = try? String(contentsOf: marker, encoding: .utf8), let child = Int32(value) {
        pid = child
        break
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    let child = try #require(pid)
    try #require(child > 0 && kill(child, 0) == 0)
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(kill(child, 0) == -1 && errno == ESRCH)
  }

  @Test func `a missing AppleScript result cannot become named dependency text`() async throws {
    let dispatcher = ScriptCommandDispatcher(routes: .init(
      appleScriptInline: { _, _ in nil }, appleScriptFile: { _, _ in nil },
      jxaInline: { _ in nil }, shellInline: { _ in nil }, shellFile: { _ in nil }, clearAppleScriptCache: {},
    ))
    let script = Command.Script(
      kind: .appleScript(variant: .regular), source: .inline("fixture"),
      meta: .init(name: "Display name", variableName: "result"),
    )
    let input = inputReading("$result")
    let consumers = input.dependentScriptOutput
    #expect(consumers.count == 1)
    await #expect(throws: (any Error).self) {
      try await ServiceWorkflowValues.runAppleScript(script, using: dispatcher) {
        try input.validateScriptOutput($0, usedBy: consumers)
      }
    }
    #expect(try await ServiceWorkflowValues.runAppleScript(script, using: dispatcher) == "Display name")
  }

  @Test func `dependency detection is limited to an unshadowed consumer`() {
    let text = inputReading("prefix-$result")
    #expect(text.dependentScriptOutput.count == 1)
    #expect(inputReading("literal").dependentScriptOutput.isEmpty)
    #expect(inputReading("$resultLong", variables: ["resultLong": "different"]).dependentScriptOutput.isEmpty)
    #expect(inputReading("$result", shadowed: true).dependentScriptOutput.isEmpty)
    let laterInput = inputFor(.text(.init(input: "$result$suffix")), middleVariable: "suffix")
    #expect(laterInput.dependentScriptOutput.map(\.hasCurrentInputs) == [false])
  }

  @Test func `dependent Open validates the named result without opening anything`() throws {
    let input = inputFor(.open(.init(path: "$result")))
    let consumers = input.dependentScriptOutput
    #expect(consumers.count == 1)
    #expect(throws: ServiceWorkflowValues.Failure.invalidOpenDestination) {
      try input.validateScriptOutput("not a supported destination", usedBy: consumers)
    }
    try input.validateScriptOutput("https://example.invalid/", usedBy: consumers)
  }

  @Test func `unresolved dependency drafts are still ineligible for execution`() {
    let fixture = ScriptDependencyPreviewTests()
    #expect(!fixture.workflow(jxa: false).executionSupport.isRunnable)
    #expect(!fixture.workflow(jxa: true).executionSupport.isRunnable)
  }

  private func inputReading(
    _ text: String, variables: [String: String] = [:], shadowed: Bool = false,
  ) -> ServiceRunner.Dispatcher.Input {
    inputFor(.text(.init(input: text)), variables: variables, middleVariable: shadowed ? "result" : nil)
  }

  private func inputFor(
    _ action: ServiceRunner.Action, variables: [String: String] = [:], middleVariable: String? = nil,
  ) -> ServiceRunner.Dispatcher.Input {
    let step = ServiceRunner.Dispatcher.Step(
      metadata: .init(id: "p", variableName: "result"), payload: .text(.init(input: "producer fixture")),
    )
    var request = ServiceRunner.Dispatcher.Request(workflowID: "fixture", origin: .manual, steps: [
      step,
      .init(metadata: .init(id: "middle", variableName: middleVariable), payload: .text(.init(input: ""))),
      .init(metadata: .init(id: "consumer"), payload: action),
    ])
    request.continuation = request.followedBy(request.steps.dropFirst())
    return .init(step: step, request: request, context: .init(snapshot: .init(), variables: variables), frontmost: nil)
  }

  final class Events {
    var steps: [String] = []
    var inserted: [String] = []
  }
}
