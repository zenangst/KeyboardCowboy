import ServiceIPC

@MainActor
final class ServiceRunGate {
  enum Policy: Equatable {
    case rejectIfBusy, enqueue, latestNavigation
  }

  private typealias Admission = Result<Bool, ServiceIPC.Failure>

  private struct Waiter {
    let id: Int
    let deadline: ContinuousClock.Instant
    let policy: Policy
    let continuation: CheckedContinuation<Admission, Never>
  }

  private let clock = ContinuousClock()
  private let queueTimeout: Duration
  private var occupied = false
  private(set) var isStopped = false
  private var nextID = 0
  private var waiters: [Waiter] = []
  var pendingCount: Int { waiters.count }

  // Keep the queue deadline shorter than kc's ten-second reply timeout.
  init(queueTimeout: Duration = .seconds(7)) {
    self.queueTimeout = queueTimeout
  }

  /// Returns false if a newer navigation request replaced this one.
  @discardableResult
  func acquire(_ policy: Policy) async throws(ServiceIPC.Failure) -> Bool {
    guard !isStopped, !Task.isCancelled else { throw .unavailable }
    guard occupied else {
      occupied = true
      return true
    }
    guard policy != .rejectIfBusy else { throw .workflowBusy }

    if policy == .latestNavigation,
       let index = waiters.firstIndex(where: { $0.policy == .latestNavigation }) {
      let replaced = waiters.remove(at: index)
      let admission: Admission = clock.now < replaced.deadline ? .success(false) : .failure(.commandQueueTimedOut)
      replaced.continuation.resume(returning: admission)
    }
    guard waiters.count < 32 else { throw .commandQueueFull }

    let id = nextID
    nextID &+= 1
    let deadline = clock.now + queueTimeout
    let expiry = Task {
      do {
        try await clock.sleep(until: deadline)
        reject(id, with: .commandQueueTimedOut)
      } catch {}
    }
    defer { expiry.cancel() }
    let admission: Admission = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        waiters.append(.init(id: id, deadline: deadline, policy: policy, continuation: continuation))
      }
    } onCancel: {
      Task { @MainActor in self.reject(id, with: .unavailable) }
    }
    return try admission.get()
  }

  func release() {
    while !waiters.isEmpty {
      let waiter = waiters.removeFirst()
      if clock.now < waiter.deadline {
        // Transfer the slot before resuming, so a new arrival cannot overtake it.
        waiter.continuation.resume(returning: .success(true))
        return
      }
      waiter.continuation.resume(returning: .failure(.commandQueueTimedOut))
    }
    occupied = false
  }

  func stop() {
    isStopped = true
    for waiter in waiters { waiter.continuation.resume(returning: .failure(.unavailable)) }
    waiters.removeAll()
  }

  private func reject(_ id: Int, with failure: ServiceIPC.Failure) {
    guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }

    waiters.remove(at: index).continuation.resume(returning: .failure(failure))
  }
}
