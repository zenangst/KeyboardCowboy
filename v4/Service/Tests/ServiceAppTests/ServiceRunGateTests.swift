@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
@Test(arguments: [false, true])
func `only an uncommitted search can give up its slot`(committed: Bool) async throws {
  let gate = ServiceRunGate()
  try await gate.acquire(.rejectIfBusy)
  let search = ServiceRunGate.Search()
  var cancelled = false
  gate.allowInterruption(of: search) { cancelled = true }
  if committed {
    #expect(search.claim())
    await #expect(throws: ServiceIPC.Failure.workflowBusy) { try await gate.acquire(.rejectIfBusy) }
    #expect(!cancelled)
    gate.release(search)
  } else {
    try await gate.acquire(.rejectIfBusy)
    #expect(cancelled)
    #expect(!search.claim())
    gate.release(search)
    #expect(!gate.canAcquireImmediately)
    gate.release()
  }
  #expect(gate.canAcquireImmediately)
}

@MainActor
@Test func `configuration replacement drains waiters without releasing active work`() async throws {
  let gate = ServiceRunGate()
  defer { gate.stop() }
  try await gate.acquire(.rejectIfBusy)
  let command = Task { try await gate.acquire(.enqueue) }
  let navigation = Task { try await gate.acquire(.latestNavigation) }
  try await waitForPending(2, in: gate)
  gate.cancelPending(with: .staleConfiguration)
  #expect(gate.pendingCount == 0)
  #expect(!gate.canAcquireImmediately)
  await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await command.value }
  await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await navigation.value }
  gate.release()
  #expect(try await gate.acquire(.enqueue))
  gate.release()
}

@MainActor
@Test func `direct commands wait in order without overtaking`() async throws {
  let gate = ServiceRunGate()
  try await gate.acquire(.rejectIfBusy)
  var order: [Int] = []
  let first = Task {
    try await gate.acquire(.enqueue)
    defer { gate.release() }
    order.append(1)
  }
  defer { gate.stop() }
  try await waitForPending(1, in: gate)
  let second = Task {
    try await gate.acquire(.enqueue)
    defer { gate.release() }
    order.append(2)
  }
  try await waitForPending(2, in: gate)
  await #expect(throws: ServiceIPC.Failure.workflowBusy) { try await gate.acquire(.rejectIfBusy) }

  gate.release()
  let third = Task {
    try await gate.acquire(.enqueue)
    defer { gate.release() }
    order.append(3)
  }
  try await first.value
  try await second.value
  try await third.value
  #expect(order == [1, 2, 3])
}

@MainActor
@Test func `only the latest navigation waits behind an active run`() async throws {
  let gate = ServiceRunGate()
  try await gate.acquire(.latestNavigation)
  defer { gate.stop() }
  var order: [String] = []
  func submit(_ name: String, policy: ServiceRunGate.Policy) -> Task<Bool, any Error> {
    Task {
      guard try await gate.acquire(policy) else { return false }

      defer { gate.release() }
      order.append(name)
      return true
    }
  }

  let first = submit("old focus", policy: .latestNavigation)
  try await waitForPending(1, in: gate)
  let other = submit("unrelated", policy: .enqueue)
  try await waitForPending(2, in: gate)
  let second = submit("old Space", policy: .latestNavigation)
  #expect(try await first.value == false)
  let latest = submit("latest focus", policy: .latestNavigation)
  #expect(try await second.value == false)
  #expect(gate.pendingCount == 2)
  #expect(order.isEmpty)

  gate.release()
  #expect(try await other.value)
  #expect(try await latest.value)
  #expect(order == ["unrelated", "latest focus"])
}

@MainActor
@Test func `queued commands expire without taking the slot`() async throws {
  let gate = ServiceRunGate(queueTimeout: .milliseconds(30))
  try await gate.acquire(.rejectIfBusy)
  await #expect(throws: ServiceIPC.Failure.commandQueueTimedOut) { try await gate.acquire(.enqueue) }
  #expect(gate.pendingCount == 0)
  await #expect(throws: ServiceIPC.Failure.workflowBusy) { try await gate.acquire(.rejectIfBusy) }
  gate.release()
  try await gate.acquire(.rejectIfBusy)
  gate.release()
}

@MainActor
@Test func `cancelling A queued command removes only its waiter`() async throws {
  let gate = ServiceRunGate()
  try await gate.acquire(.rejectIfBusy)
  defer { gate.stop() }
  let cancelled = Task { try await gate.acquire(.enqueue) }
  try await waitForPending(1, in: gate)
  let next = Task {
    let acquired = try await gate.acquire(.enqueue)
    if acquired { gate.release() }
    return acquired
  }
  try await waitForPending(2, in: gate)

  cancelled.cancel()
  await #expect(throws: ServiceIPC.Failure.runCancelled) { try await cancelled.value }
  #expect(gate.pendingCount == 1)
  await #expect(throws: ServiceIPC.Failure.workflowBusy) { try await gate.acquire(.rejectIfBusy) }
  gate.release()
  #expect(try await next.value)
}

@MainActor
@Test func `cancelling before navigation replacement reports cancellation`() async throws {
  let gate = ServiceRunGate()
  try await gate.acquire(.rejectIfBusy)
  defer { gate.stop() }
  let queued = Task { try await gate.acquire(.latestNavigation) }
  try await waitForPending(1, in: gate)
  let finish = Task {
    let result = await queued.result
    gate.release()
    return result
  }

  // Replace the waiter on this actor before its cancellation handler can remove it.
  queued.cancel()
  try #require(try await gate.acquire(.latestNavigation))
  gate.release()
  await #expect(throws: ServiceIPC.Failure.runCancelled) { try await finish.value.get() }
}

@MainActor
@Test func `cancelling after handoff returns the slot`() async throws {
  let gate = ServiceRunGate()
  try await gate.acquire(.rejectIfBusy)
  defer { gate.stop() }
  let queued = Task { try await gate.acquire(.enqueue) }
  try await waitForPending(1, in: gate)

  gate.release()
  queued.cancel()
  await #expect(throws: ServiceIPC.Failure.runCancelled) { try await queued.value }
  #expect(try await gate.acquire(.rejectIfBusy))
  gate.release()
}

@MainActor
@Test func `stopping rejects queued commands`() async throws {
  let gate = ServiceRunGate()
  try await gate.acquire(.rejectIfBusy)
  let queued = Task { try await gate.acquire(.enqueue) }
  defer { gate.stop() }
  try await waitForPending(1, in: gate)
  gate.stop()
  await #expect(throws: ServiceIPC.Failure.unavailable) { try await queued.value }
  gate.release()
  await #expect(throws: ServiceIPC.Failure.unavailable) { try await gate.acquire(.enqueue) }
}

@MainActor
private func waitForPending(_ count: Int, in gate: ServiceRunGate) async throws {
  let deadline = ContinuousClock.now + .seconds(1)
  while gate.pendingCount < count, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(1))
  }
  try #require(gate.pendingCount == count)
}
