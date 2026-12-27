import Commands
@testable import ServiceApp
import Testing
import WorkflowRuntime

@MainActor
struct DependentPartialOutputTests {
  enum Fixture: CaseIterable {
    case typingLimit, repeatedWithLiteral, byteLimit, openByteLimit, openUnknownScheme
    case unicodePrefix, unicodeJoin, undecidable, invalidWhenKnown, cancelled

    var action: ServiceRunner.Action {
      switch self {
      case .repeatedWithLiteral: .text(.init(input: "$result$suffix!$result", mode: .typing))
      case .byteLimit: .text(.init(input: "$result$suffix!", mode: .paste))
      case .openByteLimit: .open(.init(path: "https://example.invalid/$result$suffix"))
      case .openUnknownScheme: .open(.init(path: "$suffix$result"))
      case .unicodeJoin: .text(.init(input: "$result$suffix💻", mode: .typing))
      default: .text(.init(input: "$result$suffix", mode: .typing))
      }
    }

    var result: String {
      switch self {
      case .typingLimit: String(repeating: "a", count: 257)
      case .repeatedWithLiteral: String(repeating: "a", count: 128)
      case .byteLimit, .openByteLimit: String(repeating: "é", count: 8192)
      case .openUnknownScheme: "example.invalid/"
      case .unicodePrefix: String(repeating: "👩", count: 257)
      case .unicodeJoin: String(repeating: "e\u{301}", count: 255) + "👩"
      case .undecidable, .invalidWhenKnown: String(repeating: "a", count: 256)
      case .cancelled: "discarded"
      }
    }

    var suffix: String {
      switch self {
      case .openUnknownScheme: "https://"
      case .unicodeJoin: "\u{200D}"
      case .invalidWhenKnown: "b"
      default: ""
      }
    }

    var stopsEarly: Bool {
      switch self {
      case .typingLimit, .repeatedWithLiteral, .byteLimit, .openByteLimit, .unicodePrefix, .cancelled: true
      case .openUnknownScheme, .unicodeJoin, .undecidable, .invalidWhenKnown: false
      }
    }
  }

  @Test(arguments: Fixture.allCases)
  func `known impossible partial expansion stops before Open and the suffix producer`(_ fixture: Fixture) async throws {
    let request = ServiceRunner.Dispatcher.Request(workflowID: "fixture", origin: .manual, steps: [
      .init(metadata: .init(id: "first", variableName: "result"), payload: .text(.init(input: ""))),
      .init(metadata: .init(id: "open"), payload: .open(.init(path: "https://example.invalid/"))),
      .init(metadata: .init(id: "suffix", variableName: "suffix"), payload: .text(.init(input: ""))),
      .init(metadata: .init(id: "consumer"), payload: fixture.action),
    ])
    var trace: [String] = []
    let executor = WorkflowRuntime.Executor<ServiceRunner.Action, ServiceRunner.RunState>(
      failurePolicy: { _, _, _ in .abort },
      dispatch: { step, request, context in
        trace.append(step.metadata.id)
        let output = step.metadata.id == "first" ? fixture.result : fixture.suffix
        if step.metadata.id == "first" || step.metadata.id == "suffix" {
          let input = ServiceRunner.Dispatcher.Input(step: step, request: request, context: context, frontmost: nil)
          if fixture == .cancelled { withUnsafeCurrentTask { $0?.cancel() } }
          try input.validateScriptOutput(output, usedBy: input.dependentScriptOutput)
        } else if step.metadata.id == "consumer" {
          switch step.payload {
          case let .text(text): _ = try ServiceWorkflowValues.resolve(text, variables: context.variables)
          case let .open(open): _ = try ServiceWorkflowValues.resolve(open, variables: context.variables)
          default: Issue.record("Unexpected consumer")
          }
        }
        return .init(snapshot: context.snapshot, output: output)
      },
    )
    let run = Task { try await executor.run(request, from: .init(snapshot: .init())) }
    if fixture == .cancelled {
      await #expect(throws: CancellationError.self) { try await run.value }
    } else if fixture.stopsEarly || fixture == .invalidWhenKnown {
      await #expect(throws: ServiceWorkflowValues.Failure.self) { try await run.value }
    } else {
      _ = try await run.value
    }
    switch fixture {
    case .invalidWhenKnown: #expect(trace == ["first", "open", "suffix"])
    default: #expect(trace == (fixture.stopsEarly ? ["first"] : ["first", "open", "suffix", "consumer"]))
    }
  }
}
