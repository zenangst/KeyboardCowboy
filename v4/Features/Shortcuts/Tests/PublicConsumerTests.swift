import Foundation
import ShortcutsFeature
import Testing

/// This file deliberately uses an ordinary import, as a downstream client would.
@Test func `public executor rejects precancelled work`() async {
  let executor = Shortcuts.Executor()
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    await #expect(throws: CancellationError.self) {
      try await executor.run("ShortcutsFeature-test-\(UUID().uuidString)", cancellation: .checkBeforeLaunch)
    }
  }
  await task.value
}

@Test func `public consumer can reference run policy and error`() {
  let executor = Shortcuts.Executor()
  let run: @Sendable (String, Shortcuts.CancellationPolicy) async throws -> String? = executor.run
  let policy: Shortcuts.CancellationPolicy = .ignore
  let error: Shortcuts.ExecutionError = .executionFailed("stderr\n")
  _ = run
  _ = policy
  #expect(error == .executionFailed("stderr\n"))
}
