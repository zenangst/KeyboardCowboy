import ServiceIPC

/// Admits one enrichment at a time. Timing out releases the reply, while the
/// owner of the AX transaction keeps its slot until the underlying call exits.
@MainActor
final class WindowDetailsAXWorker {
  typealias Values = [ServiceIPC.WindowField: ServiceIPC.WindowDetails.Value]

  private let waitUntilDeadline: @MainActor (ContinuousClock.Instant) async throws -> Void
  private var work: Task<Void, Never>?
  private var reply: CheckedContinuation<Values?, Never>?

  init(waitUntilDeadline: @escaping @MainActor (ContinuousClock.Instant) async throws -> Void = {
    try await ContinuousClock().sleep(until: $0)
  }) {
    self.waitUntilDeadline = waitUntilDeadline
  }

  func read(
    _ operation: @escaping @MainActor (ContinuousClock.Instant) async -> Values?,
  ) async -> Values? {
    guard work == nil, !Task.isCancelled else { return nil }

    let deadline = ContinuousClock.now + .milliseconds(750)
    return await withCheckedContinuation { continuation in
      reply = continuation
      let timer = Task {
        do {
          try await waitUntilDeadline(deadline)
        } catch {
          return
        }
        guard !Task.isCancelled else { return }

        work?.cancel()
        complete(with: nil)
      }
      work = Task {
        let values = await operation(deadline)
        timer.cancel()
        complete(with: ContinuousClock.now < deadline ? values : nil)
        work = nil
      }
    }
  }

  private func complete(with values: Values?) {
    let continuation = reply
    reply = nil
    continuation?.resume(returning: values)
  }
}
