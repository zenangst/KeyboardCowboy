import Configuration
import Foundation
import WorkflowRuntime

/// A destination must own the edit transaction. AX reads followed by synthetic deletes cannot implement it.
@MainActor
final class SnippetSession {
  struct Field: Sendable {
    let destination: NativeSnippetMatcher.Destination
    let processID: Int32
    let revision: UUID
    let text: String
    let selection: NSRange

    mutating func replace(ifCurrent expected: Self, range: NSRange, with input: String) -> Self? {
      guard !Task.isCancelled, destination == expected.destination, processID == expected.processID,
            revision == expected.revision, selection == expected.selection,
            text.utf8.elementsEqual(expected.text.utf8), let indices = Range(range, in: text)
      else { return nil }

      self = .init(
        destination: destination, processID: processID, revision: UUID(),
        text: text.replacingCharacters(in: indices, with: input),
        selection: NSRange(location: range.location + input.utf16.count, length: 0),
      )
      return self
    }
  }

  private let matcher: NativeSnippetMatcher
  private var generation = UUID()
  private var processID: Int32?
  private var isDelivering = false

  init?(_ configuration: ConfigurationDocument.Configuration) {
    guard let matcher = NativeSnippetMatcher(configuration) else { return nil }

    self.matcher = matcher
  }

  func cancel() {
    generation = UUID()
    processID = nil
    matcher.cancel()
  }

  /// Authorize the entire saved plan before each edit. The first insertion replaces the trigger in one operation.
  func receive(
    _ character: Character, in field: Field,
    authorized: @escaping (NativeSnippetMatcher.Match, Field) -> Bool,
    compareAndReplace: @escaping (Field, NSRange, String) -> Field?,
  ) async throws -> Bool {
    if processID != field.processID { cancel() }
    processID = field.processID
    let run = UUID()
    // New input invalidates the run but cannot start another edit before it unwinds.
    generation = run
    guard !Task.isCancelled, field.processID > 0, field.selection.length == 0 else {
      cancel()
      return false
    }
    guard !isDelivering else {
      matcher.blockUntilBoundary(at: field.destination)
      return false
    }
    guard let match = matcher.receive(character, at: field.destination, caret: field.selection.location)
    else { return false }

    var completed = false
    defer {
      if !completed, generation == run { matcher.blockUntilBoundary(at: field.destination) }
    }
    guard let range = matcher.consume(match, at: field.destination, text: field.text, selection: field.selection),
          let insertions = match.insertions, !insertions.isEmpty else { return false }

    isDelivering = true
    defer { isDelivering = false }

    let request = WorkflowRuntime.Request(
      workflowID: match.workflowID, origin: .keyboardTrigger(processIdentifier: field.processID),
      steps: insertions.map { WorkflowRuntime.Step(metadata: $0.meta, payload: $0.input) },
    )
    let executor = WorkflowRuntime.Executor<String, Field>(
      failurePolicy: { _, _, _ in .abort },
      dispatch: { step, _, context in
        let before = context.snapshot
        let edit = before.revision == field.revision ? range : before.selection
        guard self.generation == run, !Task.isCancelled, authorized(match, before),
              self.generation == run, !Task.isCancelled,
              let after = compareAndReplace(before, edit, step.payload),
              after.destination == field.destination, after.processID == field.processID,
              after.revision != before.revision, after.revision != field.revision,
              after.selection == NSRange(location: edit.location + step.payload.utf16.count, length: 0),
              let indices = Range(edit, in: before.text),
              after.text.utf8.elementsEqual(before.text.replacingCharacters(in: indices, with: step.payload).utf8)
        else { throw CancellationError() }

        return .init(snapshot: after, output: "")
      },
    )
    _ = try await executor.run(request, from: .init(snapshot: field), lane: .serial)
    // The adapter may already have committed; an invalidated run is not an unhandled input.
    guard generation == run, !Task.isCancelled else { throw CancellationError() }

    completed = true
    return true
  }
}
