@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
@Test func directCommandsWaitInOrderWithoutOvertaking() async throws {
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
@Test func onlyTheLatestNavigationWaitsBehindAnActiveRun() async throws {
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
@Test func queuedCommandsExpireWithoutTakingTheSlot() async throws {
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
@Test func stoppingRejectsQueuedCommands() async throws {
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
